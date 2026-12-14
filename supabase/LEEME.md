# Base de datos del juego (Supabase)

El juego guarda en Supabase los jugadores, los récords, las estadísticas, los reportes de fotos,
los mensajes y las listas de aves por zona. Esta carpeta tiene las instrucciones (archivos `.sql`)
con las que se creó todo, para poder rehacerlo si hiciera falta.

**Regla de seguridad:** el navegador nunca toca las tablas directamente. Solo puede llamar a unas
funciones concretas, y cada una revisa lo que recibe. Cada jugador tiene un identificador y un
secreto guardados en su navegador; sin el secreto nadie puede cambiar sus puntos ni su nombre.

## Orden para crear la base desde cero

Pegar cada archivo en Supabase > SQL Editor > New query > Run, en este orden.
Todos se pueden volver a ejecutar sin perder datos.

| # | Archivo | Qué crea |
|---|---------|----------|
| 1 | `esquema.sql` | Jugadores (`players`) y récords de la temporada 1 (`scores`, con racha; quedó archivada). Funciones `register_player`, `submit_score`, `leaderboard`, `player_rank`. |
| 2 | `partidas20.sql` | Temporada 2, partidas de 20 aves: récord por dificultad (`scores20`). Funciones `submit_run`, `leaderboard20`, `player_rank20`, `rank_for_run20`. |
| 3 | `destapadas.sql` | Agrega a `scores20` la columna de casillas destapadas y actualiza `submit_run` y `leaderboard20`. |
| 4 | `ebird.sql` | Listas de aves por zona y mes (`ebird_zones`, `ebird_lists`) y el tope de consultas por hora (`ebird_calls`). |
| 5 | `ebird-hotspots.sql` | Listas por hotspot y quincena (`ebird_spot_halves`) y el turno/pausa de eBird (`ebird_state`). |
| 6 | `admin.sql` | Estadísticas de uso (`visits`, `games`), reportes de fotos (`photo_reports`, `blocked_photos`), administradores (`admins`) y las funciones `log_visit`, `log_game`, `report_photo`, `blocked_photo_ids`, `admin_*`. |
| 7 | `mensajes.sql` | Mensajes de los jugadores al desarrollador (`messages`) y `send_message`, `admin_messages*`. |

Después:

- Publicar la función `functions/especies-zona` (la que pregunta a eBird qué aves hay en una zona)
  y guardarle el secreto `EBIRD_API_KEY` con la clave de eBird. La clave nunca va en este repositorio.
- Agregar el correo del administrador a la tabla `admins` para poder entrar a `admin.html`.

## Tablas, de un vistazo

| Tabla | Una fila es… |
|-------|--------------|
| `players` | un jugador: id, huella de su secreto, nombre (2 a 20 letras). |
| `scores` | (archivada) mejor puntaje y racha de un jugador en una dificultad, temporada 1. |
| `scores20` | mejor partida de 20 aves de un jugador en una dificultad: puntos, aciertos, casillas sin destapar y destapadas. |
| `games` | una partida jugada (terminada o abandonada), para estadísticas. |
| `visits` | un dispositivo que abrió el juego en una hora dada (sin IP ni ubicación). |
| `photo_reports` | un reporte de foto hecho por un jugador, pendiente, aprobado o rechazado. |
| `blocked_photos` | una foto que ya no vuelve a salir. |
| `admins` | un correo con acceso al panel. |
| `messages` | un mensaje enviado con «Contactar al desarrollador». |
| `ebird_zones`, `ebird_lists`, `ebird_spot_halves`, `ebird_state`, `ebird_calls` | datos de trabajo de la función `especies-zona`. |

## Nota

Los archivos son copia de los originales del proyecto (14-dic-2026), salvo `ebird-hotspots.sql`,
que se reconstruyó a partir de la base en uso.
Los cambios nuevos a la base se guardan en `supabase/migraciones/`.
