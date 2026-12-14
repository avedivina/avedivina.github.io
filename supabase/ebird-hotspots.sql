-- Avedivina: tablas de trabajo de la función especies-zona (listas por hotspot de eBird).
-- Este archivo no existía: se reconstruyó el 14-dic-2026 leyendo cómo están hoy esas tablas en Supabase.
-- Se puede volver a ejecutar sin perder datos.

-- Por cada hotspot y quincena del año (1..24): especies reportadas y en cuántos días.
create table if not exists public.ebird_spot_halves (
  loc        text not null,                       -- id del hotspot de eBird (L123456)
  half       smallint not null check (half between 1 and 24),
  country    text not null,
  status     text not null default 'building',
  species    jsonb not null default '{}'::jsonb,   -- {nombre científico: días con reporte}
  sampled    integer,                             -- días consultados
  error      text,
  started_at timestamptz default now(),
  built_at   timestamptz,
  primary key (loc, half)
);

-- Una sola fila: turno de construcción (una a la vez en todo el juego) y pausa si eBird pide esperar (429).
create table if not exists public.ebird_state (
  id            smallint primary key default 1 check (id = 1),
  busy_until    timestamptz,
  blocked_until timestamptz
);
insert into public.ebird_state (id) values (1) on conflict do nothing;

alter table public.ebird_spot_halves enable row level security;
alter table public.ebird_state       enable row level security;
revoke all on public.ebird_spot_halves, public.ebird_state from anon, authenticated;
