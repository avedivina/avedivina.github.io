-- Partidas verificadas (paso 2 de 2). Aplicar cuando el juego nuevo ya esté publicado en GitHub Pages.
-- submit_run aceptaba cualquier puntaje que el navegador mandara; desde ahora la tabla solo se llena con finish_run20.
-- Los navegadores con la versión vieja en caché reciben 'deprecated' y no suben nada (no se rompen).
create or replace function submit_run(p_id uuid, p_secret text, p_diff text, p_score integer, p_hits integer,
                                      p_hidden integer, p_opened integer default null)
returns text language sql security definer set search_path = public as $$ select 'deprecated'::text $$;
