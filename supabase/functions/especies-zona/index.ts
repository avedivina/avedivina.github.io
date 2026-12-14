// Avedivina: aves posibles en la zona durante el mes, según eBird.
//
// El juego llama a esta función con {lat, lng, radius, month}. La función:
//   1. Toma los hotspots de eBird dentro del radio y se queda con los más visitados (hasta HOTSPOTS).
//      eBird no tiene municipios para Colombia, así que la zona se define por esos hotspots.
//   2. Por cada hotspot y quincena (1-15 y 16-fin de mes) consulta los días impares de los últimos 3 años
//      y cuenta en cuántos días se reportó cada especie. Se guarda por hotspot, así se reutiliza.
//   3. Junta las dos quincenas del mes y devuelve las especies reportadas en al menos 2 días (sin rarezas);
//      en zonas con pocas listas, si así no alcanza, también las vistas un solo día.
//      Si aun así son menos de ENOUGH, amplía a la vez el radio 5 km y la ventana una quincena hacia cada
//      lado (25 km en diciembre -> 30 km del 16 nov al 15 ene -> 35 km del 1 nov al 31 ene ...),
//      hasta tener suficientes, con el radio hasta 50 km y las fechas hasta cubrir el año.
// Lo que falte se consulta en segundo plano, una construcción a la vez en todo el juego, a 1 consulta cada
// ~1,5 s y con tope por hora; si eBird responde 429 se pausa todo PAUSE_MIN minutos. Mientras tanto responde
// con lo que ya hay y growing: true.
// La clave de eBird vive en el secreto EBIRD_API_KEY.
//
// Acciones:  POST {lat,lng,radius,month}   -> lista de la zona
//            POST {action:"prefetch"}      -> arma el mes siguiente de los hotspots usados (tarea mensual)
//            POST {action:"diag", ...}     -> resumen de lo guardado para esa zona (sin la clave)

import postgres from "npm:postgres@3.4.5";

const KEY = (Deno.env.get("EBIRD_API_KEY") ?? "").trim();
const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 3 });

const YEARS = 3;            // años hacia atrás
const MIN_DAYS = 2;         // días con reporte para contar como «posible»
const ENOUGH = 80;          // especies «posibles» que se buscan; si el mes tiene menos, se amplía la ventana
const HOTSPOTS = 10;        // hotspots más visitados del radio (eBird acepta hasta 10 por consulta)
const HOURLY_CALLS = 500;   // tope de consultas a eBird por hora
const PAUSE_MIN = 15;       // si eBird responde 429, nadie le consulta durante estos minutos
const TURN_MIN = 4;         // duración máxima de un turno de construcción (una sola a la vez en todo el juego)
const CHUNK = 24;           // consultas mínimas disponibles para empezar una tanda (una quincena)
const STEP_KM = 5, MAX_KM = 50, JOBS = 2; // ampliación del radio; tandas (10 hotspots x 1 quincena) por petición
const GAP_MS = 1200;        // pausa entre consultas, para no saturar a eBird (responde 429 si se va más rápido)
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "content-type, apikey, authorization, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...CORS, "Content-Type": "application/json" } });

async function ebird(path: string) {
  for (let tries = 0; ; tries++) {
    await sql`insert into ebird_calls (hour, calls) values (date_trunc('hour', now()), 1)
              on conflict (hour) do update set calls = ebird_calls.calls + 1`;
    const r = await fetch("https://api.ebird.org/v2/" + path, {
      headers: { "x-ebirdapitoken": KEY, "Accept": "application/json", "User-Agent": "Avedivina/1.0 (juego educativo de aves)" },
    });
    if (r.ok) return r.json();
    const body = (await r.text()).slice(0, 160);
    if (r.status === 429 && tries < 1) { await sleep(15000); continue; } // eBird pide frenar: un reintento a los 15 s
    if (r.status === 429) // sigue pidiendo frenar: pausa general para todo el juego
      await sql`update ebird_state set blocked_until = now() + make_interval(mins => ${PAUSE_MIN}) where id = 1`;
    throw Object.assign(new Error(`eBird ${r.status} en ${path.split("?")[0]}: ${body}`), { status: r.status });
  }
}
const isBlocked = async () => {
  const [s] = await sql`select blocked_until > now() as b from ebird_state where id = 1`;
  return !!s?.b;
};
// Turno único: solo una construcción a la vez (y ninguna durante la pausa por 429). Devuelve false si no tocó.
async function takeTurn() {
  const r = await sql`update ebird_state set busy_until = now() + make_interval(mins => ${TURN_MIN})
                      where id = 1 and (busy_until is null or busy_until < now()) and (blocked_until is null or blocked_until < now())
                      returning id`;
  return r.length > 0;
}
const freeTurn = () => sql`update ebird_state set busy_until = null where id = 1`;
// Corre las tandas dentro del turno; si eBird pausa, se dejan para después.
function runJobs(jobs: (() => Promise<void>)[]) {
  later((async () => {
    if (!(await takeTurn())) return;
    try { for (const j of jobs) { if (await isBlocked()) break; await j(); } } finally { await freeTurn(); }
  })());
}
async function budgetLeft() {
  const [r] = await sql`select coalesce(sum(calls), 0)::int as n from ebird_calls where hour > now() - interval '1 hour'`;
  return HOURLY_CALLS - r.n;
}

const cellOf = (lat: number, lng: number, radius: number) =>
  `${(Math.round(lat * 20) / 20).toFixed(2)},${(Math.round(lng * 20) / 20).toFixed(2)},${radius}`;

// Zona -> país + hotspots más visitados del radio (se guarda 30 días).
async function zoneInfo(lat: number, lng: number, radius: number) {
  const cell = cellOf(lat, lng, radius);
  const [c] = await sql`select regions from ebird_zones where cell = ${cell} and updated_at > now() - interval '30 days'`;
  if (c) return { cell, country: c.regions[0] as string, spots: c.regions.slice(1) as string[] };
  if (await isBlocked()) throw new Error("eBird en pausa por exceso de consultas");
  const [clat, clng] = cell.split(",").map(Number);
  const hs: any[] = await ebird(`ref/hotspot/geo?lat=${clat}&lng=${clng}&dist=${Math.min(radius, 50)}&fmt=json`);
  hs.sort((a, b) => (b.numChecklistsAllTime ?? 0) - (a.numChecklistsAllTime ?? 0));
  const top = hs.slice(0, HOTSPOTS);
  const country = top[0]?.countryCode ?? "";
  const spots = top.map((h) => h.locId);
  await sql`insert into ebird_zones (cell, regions) values (${cell}, ${[country, ...spots]})
            on conflict (cell) do update set regions = excluded.regions, updated_at = now()`;
  return { cell, country, spots };
}

// Consulta una quincena para hasta 10 hotspots (eBird acepta 10 por consulta) y guarda cada uno por separado.
// Quincena h: mes m = ceil(h/2); h impar = días 1-15, h par = del 16 al final del mes.
async function build(country: string, locs: string[], half: number) {
  const got = await sql`
    insert into ebird_spot_halves (loc, half, country, status)
      select unnest(${locs}::text[]), ${half}, ${country}, 'building'
    on conflict (loc, half) do update set status = 'building', started_at = now()
      where ebird_spot_halves.status <> 'building' or ebird_spot_halves.started_at < now() - interval '3 minutes'
    returning loc`;
  const mine: string[] = got.map((r: any) => r.loc);
  if (!mine.length) return; // otro proceso ya los está consultando
  try {
    const month = Math.ceil(half / 2), second = half % 2 === 0;
    const y0 = new Date().getUTCFullYear(), m0 = new Date().getUTCMonth() + 1;
    const last = month < m0 ? y0 : y0 - 1; // último año con ese mes ya completo
    const dates: string[] = [];
    for (let y = last; y > last - YEARS; y--) {
      const dim = new Date(Date.UTC(y, month, 0)).getUTCDate();
      for (let d = second ? 17 : 1; d <= (second ? dim : 15); d += 2) dates.push(`${y}/${month}/${d}`);
    }
    if (await budgetLeft() < CHUNK) throw new Error("tope horario de consultas");
    const days = new Map<string, Map<string, number>>(mine.map((l) => [l, new Map()]));
    for (const date of dates) {
      const obs: any[] = await ebird(`data/obs/${country}/historic/${date}?detail=simple&r=${mine.join(",")}`);
      const seen = new Set<string>();
      for (const o of obs) {
        const sci = String(o.sciName || "").split(" ").slice(0, 2).join(" "); // subespecies -> especie
        if (days.has(o.locId) && /^[A-Z][a-z]+ [a-z-]+$/.test(sci)) seen.add(o.locId + "|" + sci); // sin «sp.», híbridos...
      }
      for (const k of seen) { const [l, sci] = k.split("|"); const m = days.get(l)!; m.set(sci, (m.get(sci) ?? 0) + 1); }
      await sleep(GAP_MS);
    }
    for (const [l, m] of days)
      await sql`update ebird_spot_halves set status = 'ready', species = ${sql.json(Object.fromEntries(m))}, sampled = ${dates.length},
                error = null, built_at = now() where loc = ${l} and half = ${half}`;
  } catch (e) {
    await sql`update ebird_spot_halves set status = 'error', error = ${String(e).slice(0, 300)}, built_at = now()
              where loc = any(${mine}::text[]) and half = ${half}`;
  }
}

function later(p: Promise<unknown>) {
  // @ts-ignore EdgeRuntime existe en Supabase
  if (typeof EdgeRuntime !== "undefined") EdgeRuntime.waitUntil(p); else p.catch(() => {});
}

const wrap = (h: number) => ((h - 1 + 24) % 24) + 1;
// Ventana k: las dos quincenas del mes más k quincenas a cada lado (k = 11 cubre el año).
const windowOf = (month: number, k: number) => {
  const hs = [2 * month - 1, 2 * month];
  for (let i = 1; i <= k; i++) hs.unshift(wrap(2 * month - 1 - i)), hs.push(wrap(2 * month + i));
  return [...new Set(hs)];
};
// distancia (en quincenas) de una quincena al mes: 0 = es del mes, 1 = la vecina, ...
const dist = (h: number, month: number) => {
  const d = (x: number) => Math.min(Math.abs(x - h), 24 - Math.abs(x - h));
  return h === 2 * month - 1 || h === 2 * month ? 0 : Math.min(d(2 * month - 1), d(2 * month));
};

async function zone(lat: number, lng: number, radius: number, month: number) {
  const usable = (r: any) => {
    const age = r?.built_at ? Date.now() - new Date(r.built_at).getTime() : Infinity;
    if (r?.status === "ready") return { ok: true, stale: age > 330 * 864e5 };
    if (r?.status === "error") return { ok: false, stale: age > 10 * 6e4 }; // se reintenta a los 10 minutos
    return { ok: false, stale: r?.status !== "building" || age > 3 * 6e4 };
  };
  let best: any = null, todo: { country: string; missing: [string, number][] } | null = null, refresh: any = null;
  for (let j = 0; ; j++) {
    const r = Math.min(radius + STEP_KM * j, MAX_KM), k = Math.min(j, 11);
    const z = await zoneInfo(lat, lng, r).catch((e) => { if (best) return null; throw e; }); // en pausa: se queda con lo que hay
    if (!z) break;
    const hs = windowOf(month, k), last = r === MAX_KM && k === 11;
    if (z.spots.length) {
      const rows = await sql`select loc, half, status, species, built_at from ebird_spot_halves where loc = any(${z.spots}::text[])`;
      const byKey = new Map<string, any>(rows.map((x: any) => [x.loc + "|" + x.half, x]));
      const missing: [string, number][] = [];
      for (const h of hs) for (const l of z.spots) if (!usable(byKey.get(l + "|" + h)).ok) missing.push([l, h]);
      if (missing.length) {
        todo = { country: z.country, missing: missing.filter(([l, h]) => usable(byKey.get(l + "|" + h)).stale) };
        break;
      }
      const days = new Map<string, number>();
      for (const h of hs) for (const l of z.spots)
        for (const [sp, n] of Object.entries(byKey.get(l + "|" + h).species ?? {}) as [string, number][]) days.set(sp, (days.get(sp) ?? 0) + n);
      const all = [...days].sort((a, b) => b[1] - a[1]), usual = all.filter(([, n]) => n >= MIN_DAYS);
      // sin rarezas (2+ días) si alcanza; si no, en zonas con pocas listas también cuentan las vistas un solo día
      best = { r, k, species: usual.length >= ENOUGH || all.length < ENOUGH ? usual : all };
      if (last && best.species.length < ENOUGH) best.species = all;
      if (best.species.length >= ENOUGH) {
        const old = rows.find((x: any) => hs.includes(x.half) && usable(x).stale);
        if (old) refresh = { country: z.country, missing: [[old.loc, old.half]] };
        break;
      }
    }
    if (last) break;
  }
  const job = todo ?? refresh;
  if (job && job.missing.length) {
    // agrupa por quincena (las más cercanas al mes primero) en tandas de hasta 10 hotspots
    const byHalf = new Map<number, string[]>();
    for (const [l, h] of job.missing) byHalf.set(h, [...(byHalf.get(h) ?? []), l]);
    const jobs: [string[], number][] = [];
    for (const h of [...byHalf.keys()].sort((a, b) => dist(a, month) - dist(b, month)))
      for (let i = 0; i < byHalf.get(h)!.length; i += 10) jobs.push([byHalf.get(h)!.slice(i, i + 10), h]);
    runJobs(jobs.slice(0, JOBS).map(([ls, h]) => () => build(job.country, ls, h)));
  }
  if (!best) return { status: todo ? "building" : "none" };
  const hs = windowOf(month, best.k), growing = best.species.length < ENOUGH && !(best.r === MAX_KM && best.k === 11);
  return { status: "ready", radius: best.r, from: hs[0], to: hs[hs.length - 1],
           growing, sparse: !growing && best.species.length < ENOUGH, species: best.species };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (!KEY) return json({ status: "error", error: "Falta el secreto EBIRD_API_KEY" }, 500);
  try {
    const b = await req.json().catch(() => ({}));
    if (b.action === "prefetch") {
      // Mes siguiente para los hotspots usados en los últimos 2 meses que aún no lo tengan.
      const next = (new Date().getUTCMonth() + 1) % 12 + 1;
      const rows = await sql`
        select loc, country from ebird_spot_halves where built_at > now() - interval '62 days' group by loc, country
        except select loc, country from ebird_spot_halves where half = ${2 * next} and status = 'ready'
        limit 30`;
      const jobs: [string, string[]][] = [];
      for (const c of new Set(rows.map((r: any) => r.country as string))) {
        const ls = rows.filter((r: any) => r.country === c).map((r: any) => r.loc as string);
        for (let i = 0; i < ls.length; i += 10) jobs.push([c, ls.slice(i, i + 10)]);
      }
      runJobs(jobs.slice(0, 2).map(([c, ls]) => () => build(c, ls, 2 * next - 1)).concat(jobs.slice(0, 2).map(([c, ls]) => () => build(c, ls, 2 * next))));
      return json({ status: "ok", month: next, hotspots: rows.length });
    }
    const lat = +b.lat, lng = +b.lng, radius = Math.round(+b.radius || 20), month = Math.round(+b.month);
    if (!(Math.abs(lat) <= 90 && Math.abs(lng) <= 180 && radius >= 1 && radius <= 50)) return json({ status: "error", error: "zona inválida" }, 400);
    if (!(month >= 1 && month <= 12)) return json({ status: "error", error: "mes inválido" }, 400);
    if (b.action === "diag") {
      const z = await zoneInfo(lat, lng, radius);
      const rows = await sql`select loc, half, status, error, (select count(*) from jsonb_object_keys(species)) as n
                             from ebird_spot_halves where loc = any(${z.spots}::text[]) order by loc, half`;
      return json({ ...z, rows });
    }
    return json(await zone(lat, lng, radius, month));
  } catch (e) {
    return json({ status: "error", error: String(e).slice(0, 300) }, 500);
  }
});
