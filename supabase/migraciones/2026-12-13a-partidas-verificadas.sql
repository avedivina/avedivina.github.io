-- Partidas verificadas en el servidor (paso 1 de 2).
-- El navegador ya no manda el puntaje final: avisa qué ave salió (y con qué opciones) y cómo la respondió,
-- y el servidor calcula los puntos con las mismas reglas del juego. La tabla (scores20) solo se llena desde aquí.
-- Lo que esto NO puede impedir: el navegador sabe qué ave es (descarga su foto), así que alguien que programe
-- las llamadas a mano puede acertar siempre. Pero ya no puede inventar números: necesita 20 aves registradas,
-- con su tiempo real, y cada partida queda guardada ave por ave para revisarla o borrarla desde el panel.

create table if not exists runs20 (
  id          uuid primary key,
  player_id   uuid not null references players(id),
  diff        text not null check (diff in ('polluelo', 'juvenil', 'adulto', 'reproductor')),
  started_at  timestamptz not null default now(),
  finished_at timestamptz,
  score       integer not null default 0 check (score >= 0),
  birds       smallint not null default 0,
  hits        smallint not null default 0,
  hidden      integer not null default 0,
  opened      integer not null default 0,
  flags       text[] not null default '{}'   -- p. ej. 'rapida': un ave acertada en menos de 1,5 s
);
create index if not exists runs20_player_started on runs20 (player_id, started_at desc);

create table if not exists run_birds (
  run_id      uuid not null references runs20(id) on delete cascade,
  n           smallint not null check (n between 1 and 20),
  sci         text not null,
  opts        text[] not null,
  shown_at    timestamptz not null default now(),
  answered_at timestamptz,
  pick        text,              -- null = omitida
  opened      smallint,          -- casillas destapadas en esta ave
  secs        real,              -- segundos que dice el navegador (desde la primera casilla); solo afecta al bono
  pts         integer,
  primary key (run_id, n)
);

alter table runs20 enable row level security;     -- sin políticas: solo se tocan con las funciones de abajo
alter table run_birds enable row level security;

-- Reglas del juego (copiadas de index.html: MAX, mult, n, CURVE, PENALTY, FAST, SLOW, BONUS)
create or replace function _diff20(p_diff text, out top integer, out tiles integer, out bonus boolean)
language sql immutable set search_path = public as $$
  select t, n, b from (values ('polluelo', 100, 9, false), ('juvenil', 150, 25, true),
                              ('adulto', 200, 64, true), ('reproductor', 250, 25, true)) x(d, t, n, b)
  where d = p_diff;
$$;

create or replace function _player_ok(p_id uuid, p_secret text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from players where id = p_id
                 and secret_hash = encode(sha256(convert_to(coalesce(p_secret, ''), 'UTF8')), 'hex'));
$$;

-- Empieza una partida. Idempotente: repetir la llamada con el mismo id no hace nada.
create or replace function start_run20(p_id uuid, p_secret text, p_game uuid, p_diff text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if p_game is null or not _player_ok(p_id, p_secret) then return 'forbidden'; end if;
  if (select top from _diff20(p_diff)) is null then return 'bad_diff'; end if;
  if exists (select 1 from runs20 where id = p_game) then
    return case when exists (select 1 from runs20 where id = p_game and player_id = p_id) then 'ok' else 'forbidden' end;
  end if;
  if (select count(*) from runs20 where player_id = p_id and started_at > now() - interval '1 hour') >= 40 then
    return 'limit';
  end if;
  insert into runs20 (id, player_id, diff) values (p_game, p_id, p_diff);
  return 'ok';
end $$;

-- El ave número p_n apareció en pantalla. El reloj del servidor empieza aquí.
create or replace function run_bird_shown(p_id uuid, p_secret text, p_game uuid, p_n integer, p_sci text, p_opts text[])
returns text language plpgsql security definer set search_path = public as $$
declare v_run runs20; v_last run_birds;
begin
  if not _player_ok(p_id, p_secret) then return 'forbidden'; end if;
  select * into v_run from runs20 where id = p_game and player_id = p_id for update;
  if not found then return 'no_run'; end if;
  if v_run.finished_at is not null then return 'finished'; end if;
  select * into v_last from run_birds where run_id = p_game order by n desc limit 1;
  if v_last.n = p_n and v_last.sci = p_sci then return 'ok'; end if;          -- repetida (reintento)
  if p_n <> coalesce(v_last.n, 0) + 1 then return 'bad_order'; end if;
  if v_last.n is not null and v_last.answered_at is null then return 'bad_order'; end if;
  if p_sci is null or p_opts is null or array_length(p_opts, 1) not between 2 and 4 or not (p_sci = any (p_opts))
     or (select count(distinct o) from unnest(p_opts) o) <> array_length(p_opts, 1) then
    return 'invalid';
  end if;
  insert into run_birds (run_id, n, sci, opts) values (p_game, p_n, p_sci, p_opts);
  return 'ok';
end $$;

-- Respuesta al ave p_n (p_pick null = omitida). El servidor calcula los puntos.
create or replace function run_bird_answer(p_id uuid, p_secret text, p_game uuid, p_n integer, p_pick text,
                                           p_opened integer, p_secs real)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_run runs20; v_b run_birds; d record; v_worth float8; v_speed float8; v_pts integer; v_ok boolean;
begin
  if not _player_ok(p_id, p_secret) then return jsonb_build_object('status', 'forbidden'); end if;
  select * into v_run from runs20 where id = p_game and player_id = p_id for update;
  if not found then return jsonb_build_object('status', 'no_run'); end if;
  select * into v_b from run_birds where run_id = p_game and n = p_n;
  if not found then return jsonb_build_object('status', 'bad_order'); end if;
  if v_b.answered_at is not null then                                           -- repetida (reintento)
    return jsonb_build_object('status', 'ok', 'pts', v_b.pts, 'score', v_run.score);
  end if;
  if v_run.finished_at is not null then return jsonb_build_object('status', 'finished'); end if;
  select * into d from _diff20(v_run.diff);
  if p_opened is null or p_opened < 0 or p_opened > d.tiles
     or (p_pick is not null and (p_opened < 1 or not (p_pick = any (v_b.opts)))) then
    return jsonb_build_object('status', 'invalid');
  end if;
  v_ok := coalesce(p_pick = v_b.sci, false);
  if p_pick is null then
    v_pts := 0;
  elsif v_ok then
    v_worth := d.top * exp(-4.0 * (greatest(1, p_opened) - 1) / (d.tiles - 1));
    v_speed := greatest(0, least(1, (30 - greatest(0, coalesce(p_secs, 30))) / (30 - 4.0)));
    v_pts := floor(v_worth + 0.5)::integer
           + case when d.bonus then floor(v_worth * 0.5 * v_speed + 0.5)::integer else 0 end;
  else
    v_pts := -least(floor(d.top * 0.5 + 0.5)::integer, v_run.score);
  end if;
  update run_birds set answered_at = now(), pick = p_pick, opened = p_opened, secs = p_secs, pts = v_pts
    where run_id = p_game and n = p_n;
  update runs20 set score = score + v_pts, birds = p_n,
      hits = hits + v_ok::int, hidden = hidden + case when v_ok then d.tiles - p_opened else 0 end,
      opened = opened + p_opened,
      flags = case when v_ok and now() - v_b.shown_at < interval '1.5 seconds' and not ('rapida' = any (flags))
                   then flags || 'rapida'::text else flags end
    where id = p_game
    returning score into v_run.score;
  return jsonb_build_object('status', 'ok', 'pts', v_pts, 'score', v_run.score);
end $$;

-- Cierra la partida y, si es su mejor partida, la sube a la tabla con los números del servidor.
create or replace function finish_run20(p_id uuid, p_secret text, p_game uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_run runs20;
begin
  if not _player_ok(p_id, p_secret) then return jsonb_build_object('status', 'forbidden'); end if;
  select * into v_run from runs20 where id = p_game and player_id = p_id for update;
  if not found then return jsonb_build_object('status', 'no_run'); end if;
  if v_run.finished_at is null then
    delete from run_birds where run_id = p_game and answered_at is null;      -- terminada antes de responder: no cuenta
    update runs20 set finished_at = now() where id = p_game returning * into v_run;
  end if;
  if v_run.score > 0 then
    insert into scores20 (player_id, diff, best_score, best_hits, best_hidden, best_opened)
      values (p_id, v_run.diff, v_run.score, v_run.hits, v_run.hidden, v_run.opened)
      on conflict (player_id, diff) do update set
        best_score = excluded.best_score, best_hits = excluded.best_hits, best_hidden = excluded.best_hidden,
        best_opened = excluded.best_opened, updated_at = now()
      where excluded.best_score > scores20.best_score
         or (excluded.best_score = scores20.best_score
             and (v_run.diff = 'polluelo' or excluded.best_hidden > scores20.best_hidden));
  end if;
  return jsonb_build_object('status', 'ok', 'score', v_run.score, 'birds', v_run.birds, 'hits', v_run.hits,
                            'hidden', v_run.hidden, 'opened', v_run.opened);
end $$;

revoke all on function _diff20(text), _player_ok(uuid, text) from public, anon, authenticated;
grant execute on function start_run20(uuid, text, uuid, text), run_bird_shown(uuid, text, uuid, integer, text, text[]),
  run_bird_answer(uuid, text, uuid, integer, text, integer, real), finish_run20(uuid, text, uuid) to anon, authenticated;
