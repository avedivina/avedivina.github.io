-- Avedivina: listas de aves por zona y mes según eBird (las usa la función especies-zona).
-- Ejecutar una vez en Supabase > SQL Editor. Se puede volver a ejecutar sin perder datos.
-- Solo la función (con la conexión interna de la base) lee y escribe estas tablas; la clave pública no tiene acceso.

create table if not exists public.ebird_zones (        -- zona (celda ~5 km + radio) -> país + hotspots de eBird
  cell       text primary key,
  regions    text[] not null,
  updated_at timestamptz not null default now()
);

create table if not exists public.ebird_lists (        -- zona + mes -> {nombre científico: días con reporte}
  region     text not null,
  month      smallint not null check (month between 1 and 12),
  status     text not null default 'building',
  species    jsonb,
  progress   integer not null default 0,   -- días ya consultados (se arma por tandas)
  sampled    integer,
  error      text,
  started_at timestamptz not null default now(),
  built_at   timestamptz,
  primary key (region, month)
);

create table if not exists public.ebird_calls (        -- consultas a eBird por hora (tope contra abusos)
  hour  timestamptz primary key,
  calls integer not null default 0
);

-- Versiones anteriores de esta tabla: estado «partial» y columna de avance.
alter table public.ebird_lists add column if not exists progress integer not null default 0;
alter table public.ebird_lists drop constraint if exists ebird_lists_status_check;
alter table public.ebird_lists add constraint ebird_lists_status_check check (status in ('building', 'partial', 'ready', 'error'));

alter table public.ebird_zones enable row level security;
alter table public.ebird_lists enable row level security;
alter table public.ebird_calls enable row level security;
revoke all on public.ebird_zones, public.ebird_lists, public.ebird_calls from anon, authenticated;

-- Tarea mensual: del 25 al fin de mes, cada hora (minuto 10, UTC), prepara por tandas el mes siguiente
-- de las zonas donde se ha jugado. Así al cambiar de mes las listas ya están listas.
create extension if not exists pg_cron;
create extension if not exists pg_net;
select cron.unschedule('avedivina-ebird-mes-siguiente')
  where exists (select 1 from cron.job where jobname = 'avedivina-ebird-mes-siguiente');
select cron.schedule('avedivina-ebird-mes-siguiente', '10 * 25-31 * *', $$
  select net.http_post(
    url     := 'https://gafxmyihoucbtbwnxaih.supabase.co/functions/v1/especies-zona',
    body    := '{"action":"prefetch"}'::jsonb,
    headers := '{"Content-Type":"application/json"}'::jsonb);
  delete from public.ebird_calls where hour < now() - interval '7 days';
$$);
