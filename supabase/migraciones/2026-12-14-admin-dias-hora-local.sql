-- Panel de admin: los días de la gráfica se contaban en hora UTC, así que en Colombia el día
-- siguiente empezaba a las 7 p. m. Ahora se cuentan en la hora del navegador del administrador
-- (o en la de Colombia si no llega). Se puede volver a ejecutar sin perder datos.
drop function if exists public.admin_stats();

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

revoke all on function public.admin_stats(text) from public, anon, service_role;
grant execute on function public.admin_stats(text) to authenticated;
