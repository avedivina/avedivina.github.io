-- Avedivina: mensajes de los jugadores al desarrollador («Contactar al desarrollador»).
-- Los jugadores solo pueden enviar (send_message); leerlos y marcarlos es solo del administrador (panel).
-- No toca ninguna tabla existente.

create table if not exists public.messages (
  id         bigint generated always as identity primary key,
  player_id  uuid,
  name       text check (char_length(name) <= 40),
  kind       text not null check (kind in ('suggestion', 'bug', 'question', 'other')),
  body       text not null check (char_length(body) between 5 and 1000),
  contact    text check (char_length(contact) <= 120),
  page       text check (char_length(page) <= 200),
  created_at timestamptz not null default now(),
  status     text not null default 'new' check (status in ('new', 'read', 'archived'))
);
create index if not exists messages_status_idx on public.messages (status, created_at desc);
create index if not exists messages_player_idx on public.messages (player_id, created_at desc);
alter table public.messages enable row level security;
revoke all on public.messages from anon, authenticated;

-- Enviar: 'ok', 'limit' (máx. 5 por jugador al día y 300 en total al día), 'bad'.
create or replace function public.send_message(p_id uuid, p_name text, p_kind text, p_body text, p_contact text, p_page text default null)
returns text language plpgsql security definer set search_path = public as $$
begin
  if p_id is null or char_length(btrim(coalesce(p_body, ''))) < 5 then return 'bad'; end if;
  if (select count(*) from messages where player_id = p_id and created_at > now() - interval '1 day') >= 5 then return 'limit'; end if;
  if (select count(*) from messages where created_at > now() - interval '1 day') >= 300 then return 'limit'; end if;
  insert into messages (player_id, name, kind, body, contact, page)
  values (p_id, nullif(left(btrim(coalesce(p_name, '')), 40), ''), p_kind, left(btrim(p_body), 1000),
          nullif(left(btrim(coalesce(p_contact, '')), 120), ''), left(p_page, 200));
  return 'ok';
exception
  when check_violation then return 'bad';
end $$;

-- Panel: mensajes por estado ('new', 'read', 'archived'), los más recientes primero.
create or replace function public.admin_messages(p_status text default 'new')
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'id', m.id, 'name', coalesce(m.name, pl.name), 'kind', m.kind, 'body', m.body, 'contact', m.contact,
      'at', m.created_at, 'status', m.status,
      'games', (select count(*) from games g where g.player_id = m.player_id))
    order by m.created_at desc), '[]')
    from (select * from messages where status = p_status order by created_at desc limit 300) m
    left join players pl on pl.id = m.player_id);
end $$;

-- Panel: cuántos mensajes nuevos hay (para el número en la pestaña).
create or replace function public.admin_messages_new()
returns integer language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return (select count(*) from messages where status = 'new');
end $$;

-- Panel: marcar un mensaje como leído, archivarlo o volverlo a «nuevo».
create or replace function public.admin_message_set(p_msg bigint, p_status text)
returns text language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  update messages set status = p_status where id = p_msg;
  return case when found then 'ok' else 'not_found' end;
exception
  when check_violation then return 'bad';
end $$;

revoke all on function public.send_message(uuid, text, text, text, text, text) from public;
revoke all on function public.admin_messages(text) from public;
revoke all on function public.admin_messages_new() from public;
revoke all on function public.admin_message_set(bigint, text) from public;
grant execute on function public.send_message(uuid, text, text, text, text, text) to anon, authenticated;
grant execute on function public.admin_messages(text) to authenticated;
grant execute on function public.admin_messages_new() to authenticated;
grant execute on function public.admin_message_set(bigint, text) to authenticated;
