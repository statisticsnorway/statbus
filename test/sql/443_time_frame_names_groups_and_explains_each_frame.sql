-- public.time_frame names every frame by its kind and returns the group the
-- frame menu lists it under, with that group's explanation (the (i) text).
-- For app.current_date 2026-06-15 with no timeline data the frames are:
--   live    Live frame (2026)      Relative frames
--   prev    Previous frame (2025)  Relative frames
--   y_2025  Fixed frame (2025)     Fixed frames
-- in that order, each with its group's explanation.
BEGIN;

\i test/setup.sql

SELECT set_config('app.current_date', '2026-06-15', true) IS NOT NULL AS date_set;

\x
SELECT ident, kind, name, "group", group_explanation
FROM public.time_frame;
\x

ROLLBACK;
