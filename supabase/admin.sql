-- Avedivina: estadísticas de uso, reportes de fotos y panel de administración.
-- (Preparado; se aplica en Supabase solo cuando Miguel lo apruebe.)
--
-- Qué guarda:
--   visits         una fila por dispositivo y hora en que abrió el juego (id anónimo del navegador, sin IP ni ubicación)
--   games          una fila por partida: dificultad, puntos, aves, si se terminó o se abandonó
--   photo_reports  reportes de fotos hechos por los jugadores
--   blocked_photos fotos aprobadas para no volver a salir en el juego
--   admins         correos que pueden entrar al panel (cuentas de Supabase Auth con el correo ya confirmado)
-- Nadie puede leer ni escribir estas tablas directamente: todo pasa por funciones.

create table if not exists public.visits (
  player_id uuid not null,
  hour      timestamptz not null,                -- hora truncada: a lo sumo una fila por dispositivo y hora
  primary key (player_id, hour)
);
create index if not exists visits_hour on public.visits (hour);

create table if not exists public.games (
  id         uuid primary key,
  player_id  uuid not null,
  diff       text not null check (diff in ('polluelo','juvenil','adulto','reproductor')),
  started_at timestamptz not null default now(),
  ended_at   timestamptz,
  birds      smallint not null default 0 check (birds between 0 and 20),   -- aves jugadas
  hits       smallint not null default 0 check (hits between 0 and 20),    -- aves acertadas
  score      integer  not null default 0 check (score between 0 and 100000),
  completed  boolean  not null default false                                -- true: llegó a las 20 aves
);
create index if not exists games_started on public.games (started_at);
create index if not exists games_player on public.games (player_id);

create table if not exists public.photo_reports (
  id         bigserial primary key,
  photo_id   bigint not null,                    -- id de la foto en iNaturalist
  photo_url  text   not null check (photo_url ~ '^https://[a-z0-9.-]*(inaturalist|amazonaws)\.[a-z./]+'),
  link       text,
  sci        text   not null,
  common     text,                               -- nombre en español que mostraba el juego
  reason     text   not null check (reason in ('no_bird','low_quality','wrong_species','not_live','other')),
  comment    text   check (char_length(comment) <= 300),
  player_id  uuid   not null,
  created_at timestamptz not null default now(),
  status     text   not null default 'pending' check (status in ('pending','approved','rejected')),
  resolved_at timestamptz,
  unique (photo_id, player_id)                   -- un reporte por foto y jugador
);
create index if not exists photo_reports_status on public.photo_reports (status, photo_id);

create table if not exists public.blocked_photos (
  photo_id   bigint primary key,
  photo_url  text not null,
  sci        text not null,
  blocked_at timestamptz not null default now()
);

create table if not exists public.admins (
  email text primary key check (email = lower(email))
);

alter table public.visits         enable row level security;
alter table public.games          enable row level security;
alter table public.photo_reports  enable row level security;
alter table public.blocked_photos enable row level security;
alter table public.admins         enable row level security;
revoke all on public.visits, public.games, public.photo_reports, public.blocked_photos, public.admins from anon, authenticated;

/* ---------- desde el juego (cualquiera) ---------- */

-- El juego avisa al abrirse (como mucho una vez por hora por dispositivo).
create or replace function public.log_visit(p_id uuid)
returns void language sql security definer set search_path = public as $$
  insert into visits (player_id, hour) values (p_id, date_trunc('hour', now())) on conflict do nothing;
$$;

-- El juego avisa al empezar una partida y al terminarla (la misma fila se actualiza).
create or replace function public.log_game(p_game uuid, p_id uuid, p_diff text, p_birds integer, p_hits integer, p_score integer, p_done boolean, p_completed boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_game is null or p_id is null then return; end if;
  insert into games (id, player_id, diff, birds, hits, score, completed, ended_at)
  values (p_game, p_id, p_diff, greatest(0, least(20, p_birds)), greatest(0, least(20, p_hits)), greatest(0, least(100000, p_score)),
          coalesce(p_completed, false), case when p_done then now() end)
  on conflict (id) do update set
    birds = excluded.birds, hits = excluded.hits, score = excluded.score, completed = excluded.completed,
    ended_at = coalesce(games.ended_at, excluded.ended_at)
  where games.player_id = excluded.player_id and games.ended_at is null;  -- una partida cerrada ya no cambia
end $$;

-- Reportar una foto. Respuestas: 'ok', 'dup' (ya la había reportado), 'limit' (demasiados reportes hoy), 'bad'.
create or replace function public.report_photo(p_id uuid, p_photo bigint, p_url text, p_link text, p_sci text, p_common text, p_reason text, p_comment text)
returns text language plpgsql security definer set search_path = public as $$
begin
  if p_id is null or p_photo is null or p_sci is null then return 'bad'; end if;
  if (select count(*) from photo_reports where player_id = p_id and created_at > now() - interval '1 day') >= 30 then return 'limit'; end if;
  insert into photo_reports (photo_id, photo_url, link, sci, common, reason, comment, player_id)
  values (p_photo, p_url, left(p_link, 300), left(p_sci, 120), left(p_common, 120), p_reason, nullif(left(btrim(coalesce(p_comment, '')), 300), ''), p_id);
  return 'ok';
exception
  when unique_violation then return 'dup';
  when check_violation  then return 'bad';
end $$;

-- Lista de fotos bloqueadas (el juego la descarga para no mostrarlas).
create or replace function public.blocked_photo_ids()
returns bigint[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(photo_id), '{}') from blocked_photos;
$$;

/* ---------- panel de administración (solo correos en admins, con sesión iniciada) ---------- */

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public, auth as $$
  select exists (
    select 1 from auth.users u join public.admins a on a.email = lower(u.email)
    where u.id = auth.uid() and u.email_confirmed_at is not null);
$$;

drop function if exists public.admin_stats();  -- versión vieja, sin zona horaria
create or replace function public.admin_stats(p_tz text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r jsonb; tz text := 'America/Bogota'; today date;
begin
  if not is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  -- Los días se cuentan en la hora del administrador (la del navegador; si no llega o no es válida, la de Colombia).
  if p_tz is not null and exists (select 1 from pg_timezone_names where name = p_tz) then tz := p_tz; end if;
  today := (now() at time zone tz)::date;
  select jsonb_build_object(
    'people', jsonb_build_object(
      'h24', (select count(distinct player_id) from visits where hour > now() - interval '24 hours'),
      'd7',  (select count(distinct player_id) from visits where hour > now() - interval '7 days'),
      'd30', (select count(distinct player_id) from visits where hour > now() - interval '30 days'),
      'total', (select count(distinct player_id) from visits),
      'new24', (select count(*) from (select player_id from visits group by player_id having min(hour) > now() - interval '24 hours') x)),
    'games', jsonb_build_object(
      'h24', (select count(*) from games where started_at > now() - interval '24 hours'),
      'd7',  (select count(*) from games where started_at > now() - interval '7 days'),
      'total', (select count(*) from games),
      'done24', (select count(*) from games where completed and started_at > now() - interval '24 hours'),
      'done7',  (select count(*) from games where completed and started_at > now() - interval '7 days'),
      'doneTotal', (select count(*) from games where completed),
      'players24', (select count(distinct player_id) from games where started_at > now() - interval '24 hours')),
    'registered', jsonb_build_object(
      'total', (select count(*) from players),
      'd7', (select count(*) from players where created_at > now() - interval '7 days')),
    'byDiff', (select coalesce(jsonb_agg(x order by x->>'diff'), '[]') from (
      select jsonb_build_object('diff', diff, 'games', count(*), 'completed', count(*) filter (where completed),
        'avgScore', round(avg(score) filter (where completed)), 'avgHits', round(avg(hits) filter (where completed), 1)) x
      from games where started_at > now() - interval '30 days' group by diff) t),
    'days', (select coalesce(jsonb_agg(jsonb_build_object('day', d, 'people', coalesce(p.n, 0), 'games', coalesce(g.n, 0)) order by d), '[]')
      from (select today - i d from generate_series(0, 13) i) s
      left join (select (hour at time zone tz)::date dd, count(distinct player_id) n from visits group by 1) p on p.dd = s.d
      left join (select (started_at at time zone tz)::date dd, count(*) n from games group by 1) g on g.dd = s.d),
    'tz', tz,
    'topPlayers', (select coalesce(jsonb_agg(x), '[]') from (
      select jsonb_build_object('name', coalesce(pl.name, 'Sin nombre'), 'games', count(*), 'completed', count(*) filter (where g.completed),
        'best', max(g.score), 'last', max(g.started_at)) x
      from games g left join players pl on pl.id = g.player_id
      where g.started_at > now() - interval '30 days'
      group by g.player_id, pl.name order by count(*) desc limit 15) t),
    'reports', jsonb_build_object(
      'pendingPhotos', (select count(distinct photo_id) from photo_reports where status = 'pending'),
      'blocked', (select count(*) from blocked_photos))
  ) into r;
  return r;
end $$;

-- Reportes agrupados por foto. p_status: 'pending', 'approved' o 'rejected'.
create or replace function public.admin_reports(p_status text default 'pending')
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(x order by (x->>'last') desc), '[]') from (
    select jsonb_build_object(
      'photo_id', r.photo_id, 'url', max(r.photo_url), 'link', max(r.link), 'sci', max(r.sci), 'common', max(r.common),
      'count', count(*), 'first', min(r.created_at), 'last', max(r.created_at), 'resolved', max(r.resolved_at),
      'reasons', (select jsonb_object_agg(reason, n) from (select reason, count(*) n from photo_reports q
                   where q.photo_id = r.photo_id and q.status = p_status group by reason) z),
      'comments', coalesce(jsonb_agg(jsonb_build_object('text', r.comment, 'name', pl.name, 'at', r.created_at))
                   filter (where r.comment is not null), '[]'),
      'blocked', exists (select 1 from blocked_photos b where b.photo_id = r.photo_id)) x
    from photo_reports r left join players pl on pl.id = r.player_id
    where r.status = p_status
    group by r.photo_id
    limit 300) t);
end $$;

-- Aprobar (la foto se bloquea) o rechazar todos los reportes pendientes de una foto.
create or replace function public.admin_resolve(p_photo bigint, p_approve boolean)
returns text language plpgsql security definer set search_path = public as $$
declare v record;
begin
  if not is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  select max(photo_url) url, max(sci) sci into v from photo_reports where photo_id = p_photo;
  if v.url is null then return 'not_found'; end if;
  update photo_reports set status = case when p_approve then 'approved' else 'rejected' end, resolved_at = now()
    where photo_id = p_photo and status = 'pending';
  if p_approve then
    insert into blocked_photos (photo_id, photo_url, sci) values (p_photo, v.url, v.sci) on conflict do nothing;
  end if;
  return 'ok';
end $$;

-- Desbloquear una foto aprobada por error (vuelve a poder salir; sus reportes quedan como rechazados).
create or replace function public.admin_unblock(p_photo bigint)
returns text language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  delete from blocked_photos where photo_id = p_photo;
  update photo_reports set status = 'rejected', resolved_at = now() where photo_id = p_photo and status = 'approved';
  return 'ok';
end $$;

revoke all on function public.log_visit(uuid) from public;
revoke all on function public.log_game(uuid, uuid, text, integer, integer, integer, boolean, boolean) from public;
revoke all on function public.report_photo(uuid, bigint, text, text, text, text, text, text) from public;
revoke all on function public.blocked_photo_ids() from public;
revoke all on function public.is_admin() from public;
revoke all on function public.admin_stats(text) from public;
revoke all on function public.admin_reports(text) from public;
revoke all on function public.admin_resolve(bigint, boolean) from public;
revoke all on function public.admin_unblock(bigint) from public;
grant execute on function public.log_visit(uuid) to anon, authenticated;
grant execute on function public.log_game(uuid, uuid, text, integer, integer, integer, boolean, boolean) to anon, authenticated;
grant execute on function public.report_photo(uuid, bigint, text, text, text, text, text, text) to anon, authenticated;
grant execute on function public.blocked_photo_ids() to anon, authenticated;
grant execute on function public.is_admin() to authenticated;
grant execute on function public.admin_stats(text) to authenticated;
grant execute on function public.admin_reports(text) to authenticated;
grant execute on function public.admin_resolve(bigint, boolean) to authenticated;
grant execute on function public.admin_unblock(bigint) to authenticated;

-- Correo del administrador (se completa al aprobar):
-- insert into public.admins (email) values ('<correo>') on conflict do nothing;
