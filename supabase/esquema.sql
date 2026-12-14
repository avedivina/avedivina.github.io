-- Avedivina: jugadores y récords por dificultad.
-- Ejecutar una sola vez en Supabase > SQL Editor > New query > pegar todo > Run.
-- Se puede volver a ejecutar sin perder datos.
--
-- Seguridad: las tablas no se pueden leer ni escribir directamente con la clave pública.
-- El juego solo usa las cuatro funciones de abajo. Cada jugador tiene un identificador y un
-- secreto aleatorios guardados en su navegador; sin el secreto nadie puede cambiar sus puntos ni su nombre.

create table if not exists public.players (
  id          uuid primary key,
  secret_hash text not null,
  name        text not null check (char_length(name) between 2 and 20),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create unique index if not exists players_name_unique on public.players (lower(name));

create table if not exists public.scores (
  player_id   uuid not null references public.players(id) on delete cascade,
  diff        text not null check (diff in ('polluelo', 'juvenil', 'adulto', 'reproductor')),
  best_score  integer not null default 0 check (best_score >= 0),
  best_streak integer not null default 0 check (best_streak >= 0),
  updated_at  timestamptz not null default now(),
  primary key (player_id, diff)
);
create index if not exists scores_rank on public.scores (diff, best_score desc, best_streak desc);

alter table public.players enable row level security;
alter table public.scores  enable row level security;
-- Sin políticas: acceso directo denegado. Solo las funciones (security definer) tocan las tablas.
revoke all on public.players, public.scores from anon, authenticated;

-- Crea el jugador o cambia su nombre. Devuelve: ok | name_taken | bad_name | forbidden
create or replace function public.register_player(p_id uuid, p_secret text, p_name text)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_name text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  v_hash text;
  v_old  text;
begin
  if p_id is null or p_secret is null or char_length(p_secret) < 20 then return 'forbidden'; end if;
  if char_length(v_name) < 2 or char_length(v_name) > 20 then return 'bad_name'; end if;
  v_hash := encode(sha256(convert_to(p_secret, 'UTF8')), 'hex');
  select secret_hash into v_old from players where id = p_id;
  if found and v_old <> v_hash then return 'forbidden'; end if;
  if exists (select 1 from players where lower(name) = lower(v_name) and id <> p_id) then return 'name_taken'; end if;
  insert into players (id, secret_hash, name) values (p_id, v_hash, v_name)
    on conflict (id) do update set name = excluded.name, updated_at = now();
  return 'ok';
exception when unique_violation then
  return 'name_taken';
end $$;

-- Guarda el mejor puntaje y la mejor racha (solo sube, nunca baja).
-- Rechaza valores imposibles: el máximo por ave es 89, 144, 197 o 240 según la dificultad.
-- Devuelve: ok | forbidden | bad_diff | invalid
create or replace function public.submit_score(p_id uuid, p_secret text, p_diff text, p_score integer, p_streak integer)
returns text language plpgsql security definer set search_path = public as $$
declare v_max integer;
begin
  if not exists (select 1 from players where id = p_id
                 and secret_hash = encode(sha256(convert_to(coalesce(p_secret, ''), 'UTF8')), 'hex')) then
    return 'forbidden';
  end if;
  v_max := case p_diff when 'polluelo' then 89 when 'juvenil' then 144 when 'adulto' then 197 when 'reproductor' then 240 end;
  if v_max is null then return 'bad_diff'; end if;
  if p_score is null or p_streak is null or p_score < 0 or p_streak < 0 or p_streak > 5000
     or p_score > p_streak * v_max then
    return 'invalid';
  end if;
  insert into scores (player_id, diff, best_score, best_streak) values (p_id, p_diff, p_score, p_streak)
    on conflict (player_id, diff) do update set
      best_score  = greatest(scores.best_score,  excluded.best_score),
      best_streak = greatest(scores.best_streak, excluded.best_streak),
      updated_at  = case when excluded.best_score > scores.best_score or excluded.best_streak > scores.best_streak
                         then now() else scores.updated_at end;
  return 'ok';
end $$;

-- Tabla de una dificultad: los mejores por puntaje de partida (empate: mayor racha, luego quien llegó antes).
create or replace function public.leaderboard(p_diff text, p_limit integer default 20)
returns table (player_id uuid, name text, best_score integer, best_streak integer)
language sql stable security definer set search_path = public as $$
  select s.player_id, p.name, s.best_score, s.best_streak
  from scores s join players p on p.id = s.player_id
  where s.diff = p_diff and s.best_score > 0
  order by s.best_score desc, s.best_streak desc, s.updated_at asc
  limit least(greatest(coalesce(p_limit, 20), 1), 100);
$$;

-- Puesto de un jugador en una dificultad (para mostrarlo aunque no esté entre los primeros).
create or replace function public.player_rank(p_diff text, p_id uuid)
returns integer language sql stable security definer set search_path = public as $$
  select case when me.best_score is null or me.best_score = 0 then null else
    (select count(*)::integer + 1 from scores s
      where s.diff = p_diff and s.best_score > 0
        and (s.best_score > me.best_score
             or (s.best_score = me.best_score and s.best_streak > me.best_streak)
             or (s.best_score = me.best_score and s.best_streak = me.best_streak and s.updated_at < me.updated_at)))
  end
  from (select best_score, best_streak, updated_at from scores where diff = p_diff and player_id = p_id) me;
$$;

revoke all on function public.register_player(uuid, text, text)                  from public;
revoke all on function public.submit_score(uuid, text, text, integer, integer)   from public;
revoke all on function public.leaderboard(text, integer)                         from public;
revoke all on function public.player_rank(text, uuid)                            from public;
grant execute on function public.register_player(uuid, text, text)                to anon, authenticated;
grant execute on function public.submit_score(uuid, text, text, integer, integer) to anon, authenticated;
grant execute on function public.leaderboard(text, integer)                       to anon, authenticated;
grant execute on function public.player_rank(text, uuid)                          to anon, authenticated;
