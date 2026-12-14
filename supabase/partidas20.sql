-- Avedivina, temporada 2: partidas de 20 aves.
-- Cada jugador guarda, por dificultad, su mejor partida: puntos, aciertos (de 20) y casillas sin destapar.
-- La tabla anterior (scores, con racha) queda archivada: no se borra ni se muestra.
-- Se puede volver a ejecutar sin perder datos.

create table if not exists public.scores20 (
  player_id   uuid not null references public.players(id) on delete cascade,
  diff        text not null check (diff in ('polluelo', 'juvenil', 'adulto', 'reproductor')),
  best_score  integer not null check (best_score >= 0),
  best_hits   integer not null check (best_hits between 0 and 20),
  best_hidden integer not null check (best_hidden >= 0),
  updated_at  timestamptz not null default now(),
  primary key (player_id, diff)
);
create index if not exists scores20_rank on public.scores20 (diff, best_score desc, best_hidden desc);
alter table public.scores20 enable row level security;
revoke all on public.scores20 from anon, authenticated;

-- Guarda la partida si es la mejor del jugador en esa dificultad (más puntos; empate: más casillas sin destapar).
-- Límites por ave acertada: 100 × multiplicador con una casilla (100/150/200/250) + 50 % por rapidez => 150/225/300/375.
-- Responder mal resta puntos, así que el total nunca supera aciertos × máximo.
-- Devuelve: ok | forbidden | bad_diff | invalid
create or replace function public.submit_run(p_id uuid, p_secret text, p_diff text, p_score integer, p_hits integer, p_hidden integer)
returns text language plpgsql security definer set search_path = public as $$
declare v_max integer; v_tiles integer;
begin
  if not exists (select 1 from players where id = p_id
                 and secret_hash = encode(sha256(convert_to(coalesce(p_secret, ''), 'UTF8')), 'hex')) then
    return 'forbidden';
  end if;
  select m, t into v_max, v_tiles from (values ('polluelo', 150, 9), ('juvenil', 225, 25), ('adulto', 300, 64), ('reproductor', 375, 25)) x(d, m, t)
    where d = p_diff;
  if v_max is null then return 'bad_diff'; end if;
  if p_score is null or p_hits is null or p_hidden is null or p_score < 0 or p_hits < 0 or p_hits > 20 or p_hidden < 0
     or p_score > p_hits * v_max or p_hidden > p_hits * (v_tiles - 1) then
    return 'invalid';
  end if;
  insert into scores20 (player_id, diff, best_score, best_hits, best_hidden) values (p_id, p_diff, p_score, p_hits, p_hidden)
    on conflict (player_id, diff) do update set
      best_score = excluded.best_score, best_hits = excluded.best_hits, best_hidden = excluded.best_hidden, updated_at = now()
    where excluded.best_score > scores20.best_score
       or (excluded.best_score = scores20.best_score and excluded.best_hidden > scores20.best_hidden);
  return 'ok';
end $$;

-- Tabla de una dificultad: más puntos; empate: más casillas sin destapar; luego quien llegó antes.
create or replace function public.leaderboard20(p_diff text, p_limit integer default 20)
returns table (player_id uuid, name text, best_score integer, best_hits integer, best_hidden integer)
language sql stable security definer set search_path = public as $$
  select s.player_id, p.name, s.best_score, s.best_hits, s.best_hidden
  from scores20 s join players p on p.id = s.player_id
  where s.diff = p_diff and s.best_score > 0
  order by s.best_score desc, s.best_hidden desc, s.updated_at asc
  limit least(greatest(coalesce(p_limit, 20), 1), 100);
$$;

-- Puesto de un jugador (para mostrarlo aunque no esté entre los primeros).
create or replace function public.player_rank20(p_diff text, p_id uuid)
returns integer language sql stable security definer set search_path = public as $$
  select case when me.best_score is null or me.best_score = 0 then null else
    (select count(*)::integer + 1 from scores20 s
      where s.diff = p_diff and s.best_score > 0
        and (s.best_score > me.best_score
             or (s.best_score = me.best_score and s.best_hidden > me.best_hidden)
             or (s.best_score = me.best_score and s.best_hidden = me.best_hidden and s.updated_at < me.updated_at)))
  end
  from (select best_score, best_hidden, updated_at from scores20 where diff = p_diff and player_id = p_id) me;
$$;

revoke all on function public.submit_run(uuid, text, text, integer, integer, integer) from public;
revoke all on function public.leaderboard20(text, integer)                          from public;
revoke all on function public.player_rank20(text, uuid)                             from public;
grant execute on function public.submit_run(uuid, text, text, integer, integer, integer) to anon, authenticated;
grant execute on function public.leaderboard20(text, integer)                          to anon, authenticated;
grant execute on function public.player_rank20(text, uuid)                             to anon, authenticated;

-- Puesto que ocuparía una partida con estos puntos y casillas sin destapar, sin guardarla
-- (la tabla del final de la partida la muestra aunque no sea el récord del jugador).
-- p_exclude: jugador cuya fila no se cuenta (cuando la partida reemplaza su propio récord).
create or replace function public.rank_for_run20(p_diff text, p_score integer, p_hidden integer, p_exclude uuid default null)
returns integer language sql stable security definer set search_path = public as $$
  select count(*)::integer + 1 from scores20 s
  where s.diff = p_diff and s.best_score > 0
    and (p_exclude is null or s.player_id <> p_exclude)
    and (s.best_score > coalesce(p_score, 0)
         or (s.best_score = coalesce(p_score, 0) and s.best_hidden >= coalesce(p_hidden, 0)));
$$;
revoke all on function public.rank_for_run20(text, integer, integer, uuid) from public;
grant execute on function public.rank_for_run20(text, integer, integer, uuid) to anon, authenticated;

-- Cambio posterior: Polluelo (modo para niños) no tiene bono por rapidez (máximo 100 por ave)
-- y, en empate de puntos, queda arriba quien jugó más recientemente. Se aplicó en Supabase como la
-- migración «polluelo_sin_bono_empate_reciente», que reemplaza submit_run, leaderboard20, player_rank20 y rank_for_run20.
create or replace function public.submit_run(p_id uuid, p_secret text, p_diff text, p_score integer, p_hits integer, p_hidden integer)
returns text language plpgsql security definer set search_path = public as $$
declare v_max integer; v_tiles integer;
begin
  if not exists (select 1 from players where id = p_id
                 and secret_hash = encode(sha256(convert_to(coalesce(p_secret, ''), 'UTF8')), 'hex')) then
    return 'forbidden';
  end if;
  select m, t into v_max, v_tiles from (values ('polluelo', 100, 9), ('juvenil', 225, 25), ('adulto', 300, 64), ('reproductor', 375, 25)) x(d, m, t)
    where d = p_diff;
  if v_max is null then return 'bad_diff'; end if;
  if p_score is null or p_hits is null or p_hidden is null or p_score < 0 or p_hits < 0 or p_hits > 20 or p_hidden < 0
     or p_score > p_hits * v_max or p_hidden > p_hits * (v_tiles - 1) then
    return 'invalid';
  end if;
  insert into scores20 (player_id, diff, best_score, best_hits, best_hidden) values (p_id, p_diff, p_score, p_hits, p_hidden)
    on conflict (player_id, diff) do update set
      best_score = excluded.best_score, best_hits = excluded.best_hits, best_hidden = excluded.best_hidden, updated_at = now()
    where excluded.best_score > scores20.best_score
       or (excluded.best_score = scores20.best_score and (p_diff = 'polluelo' or excluded.best_hidden > scores20.best_hidden));
  return 'ok';
end $$;

create or replace function public.leaderboard20(p_diff text, p_limit integer default 20)
returns table (player_id uuid, name text, best_score integer, best_hits integer, best_hidden integer)
language sql stable security definer set search_path = public as $$
  select s.player_id, p.name, s.best_score, s.best_hits, s.best_hidden
  from scores20 s join players p on p.id = s.player_id
  where s.diff = p_diff and s.best_score > 0
  order by s.best_score desc,
    case when p_diff = 'polluelo' then 0 else s.best_hidden end desc,
    case when p_diff = 'polluelo' then extract(epoch from s.updated_at) else -extract(epoch from s.updated_at) end desc
  limit least(greatest(coalesce(p_limit, 20), 1), 100);
$$;

create or replace function public.player_rank20(p_diff text, p_id uuid)
returns integer language sql stable security definer set search_path = public as $$
  select case when me.best_score is null or me.best_score = 0 then null else
    (select count(*)::integer + 1 from scores20 s
      where s.diff = p_diff and s.best_score > 0
        and (s.best_score > me.best_score
             or (p_diff = 'polluelo' and s.best_score = me.best_score and s.updated_at > me.updated_at)
             or (p_diff <> 'polluelo' and s.best_score = me.best_score and s.best_hidden > me.best_hidden)
             or (p_diff <> 'polluelo' and s.best_score = me.best_score and s.best_hidden = me.best_hidden and s.updated_at < me.updated_at)))
  end
  from (select best_score, best_hidden, updated_at from scores20 where diff = p_diff and player_id = p_id) me;
$$;

create or replace function public.rank_for_run20(p_diff text, p_score integer, p_hidden integer, p_exclude uuid default null)
returns integer language sql stable security definer set search_path = public as $$
  select count(*)::integer + 1 from scores20 s
  where s.diff = p_diff and s.best_score > 0
    and (p_exclude is null or s.player_id <> p_exclude)
    and (s.best_score > coalesce(p_score, 0)
         or (p_diff <> 'polluelo' and s.best_score = coalesce(p_score, 0) and s.best_hidden >= coalesce(p_hidden, 0)));
$$;
