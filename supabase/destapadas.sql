-- Avedivina: «Destapadas» cuenta todas las casillas abiertas en la partida (también en las aves falladas u omitidas).
-- Antes solo se podían calcular las de las aves acertadas (aves acertadas × casillas − casillas sin destapar).
-- No borra ni cambia ningún puntaje: solo agrega una columna. Los récords viejos quedan sin el dato y
-- la tabla les sigue mostrando el cálculo anterior hasta que el jugador haga un nuevo récord.
-- (Preparado; se aplica en Supabase solo cuando Miguel lo apruebe.)

alter table public.scores20 add column if not exists best_opened integer check (best_opened >= 0);

-- submit_run con un dato más (p_opened, opcional: las páginas viejas que no lo envían siguen funcionando).
drop function if exists public.submit_run(uuid, text, text, integer, integer, integer);
create or replace function public.submit_run(p_id uuid, p_secret text, p_diff text, p_score integer, p_hits integer, p_hidden integer, p_opened integer default null)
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
     or p_score > p_hits * v_max or p_hidden > p_hits * (v_tiles - 1)
     or (p_opened is not null and (p_opened < p_hits or p_opened > 20 * v_tiles)) then
    return 'invalid';
  end if;
  insert into scores20 (player_id, diff, best_score, best_hits, best_hidden, best_opened) values (p_id, p_diff, p_score, p_hits, p_hidden, p_opened)
    on conflict (player_id, diff) do update set
      best_score = excluded.best_score, best_hits = excluded.best_hits, best_hidden = excluded.best_hidden,
      best_opened = excluded.best_opened, updated_at = now()
    where excluded.best_score > scores20.best_score
       or (excluded.best_score = scores20.best_score and (p_diff = 'polluelo' or excluded.best_hidden > scores20.best_hidden));
  return 'ok';
end $$;

-- leaderboard20 devuelve también best_opened (el orden de la tabla no cambia).
drop function if exists public.leaderboard20(text, integer);
create or replace function public.leaderboard20(p_diff text, p_limit integer default 20)
returns table(player_id uuid, name text, best_score integer, best_hits integer, best_hidden integer, best_opened integer)
language sql stable security definer set search_path = public as $$
  select s.player_id, p.name, s.best_score, s.best_hits, s.best_hidden, s.best_opened
  from scores20 s join players p on p.id = s.player_id
  where s.diff = p_diff and s.best_score > 0
  order by s.best_score desc,
    case when p_diff = 'polluelo' then 0 else s.best_hidden end desc,
    case when p_diff = 'polluelo' then extract(epoch from s.updated_at) else -extract(epoch from s.updated_at) end desc
  limit least(greatest(coalesce(p_limit, 20), 1), 100);
$$;

revoke all on function public.submit_run(uuid, text, text, integer, integer, integer, integer) from public;
revoke all on function public.leaderboard20(text, integer) from public;
grant execute on function public.submit_run(uuid, text, text, integer, integer, integer, integer) to anon, authenticated;
grant execute on function public.leaderboard20(text, integer) to anon, authenticated;
