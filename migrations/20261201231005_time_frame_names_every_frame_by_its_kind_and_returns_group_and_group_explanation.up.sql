-- gt3ag0: every frame is named by its kind (Fixed frame (YYYY), was Frame YYYY)
-- and the view returns the group the frame menu lists it under and the group's
-- explanation, so the app keeps no copy of headings or explanations.
-- Every UNION branch names its columns, so the view prints the same definition
-- whether it was migrated or restored from its print (pg_dump, the seed).
BEGIN;

CREATE OR REPLACE VIEW public.time_frame
WITH (security_invoker = on) AS
WITH today AS (
    SELECT COALESCE(NULLIF(current_setting('app.current_date', true), '')::date, CURRENT_DATE) AS date
), years AS (
    SELECT EXTRACT(year FROM today.date)::integer AS current_year FROM today
), frames AS (
    SELECT 'live'::text AS ident,
           'live'::public.time_frame_kind AS kind,
           format('Live frame (%s)', y.current_year) AS name,
           make_date(y.current_year, 1, 1) AS valid_from,
           'infinity'::date AS valid_to,
           today.date AS valid_on,
           y.current_year AS year,
           NULL::text AS equals_frame_ident
    FROM years AS y CROSS JOIN today
    UNION ALL
    SELECT 'prev'::text AS ident,
           'relative'::public.time_frame_kind AS kind,
           format('Previous frame (%s)', y.current_year - 1) AS name,
           make_date(y.current_year - 1, 1, 1) AS valid_from,
           make_date(y.current_year - 1, 12, 31) AS valid_to,
           make_date(y.current_year - 1, 12, 31) AS valid_on,
           y.current_year - 1 AS year,
           NULL::text AS equals_frame_ident
    FROM years AS y
    UNION ALL
    SELECT 'y_' || fy.year AS ident,
           'fixed'::public.time_frame_kind AS kind,
           format('Fixed frame (%s)', fy.year) AS name,
           make_date(fy.year, 1, 1) AS valid_from,
           make_date(fy.year, 12, 31) AS valid_to,
           make_date(fy.year, 12, 31) AS valid_on,
           fy.year AS year,
           CASE WHEN fy.year = y.current_year - 1 THEN 'prev' END AS equals_frame_ident
    FROM years AS y
    CROSS JOIN LATERAL (
        -- The previous year always, and every earlier year with data.
        SELECT ty.year FROM public.timesegments_years AS ty WHERE ty.year < y.current_year
        UNION
        SELECT y.current_year - 1 AS year
    ) AS fy
)
SELECT f.ident, f.kind, f.name, f.valid_from, f.valid_to, f.valid_on, f.year, f.equals_frame_ident,
       g."group", g.group_explanation
FROM frames AS f
CROSS JOIN LATERAL (
    SELECT CASE WHEN f.kind = 'fixed' THEN 'Fixed frames' ELSE 'Relative frames' END AS "group",
           CASE WHEN f.kind = 'fixed'
                THEN 'One closed year named by its number, the same year forever. Use it to look back at, or load into, that particular year. A fixed frame equal to a relative frame is listed only under the relative frame in the menu.'
                ELSE 'These frames move on 1 January. Live frame is the current year onwards, as the register looks today: new imports and edits land here. Previous frame is last year, so a recurring import job on it loads last year every year.'
           END AS group_explanation
) AS g
ORDER BY f.kind, f.valid_from DESC;

COMMENT ON VIEW public.time_frame IS
'The time frames a user looks at the timelines through, for the current date (app.current_date, else CURRENT_DATE): the live frame (ident live), the relative frame for the previous year (ident prev) and a fixed frame per closed year (ident y_YYYY) for the previous year and every earlier year with data. Each row carries its name, its menu group and the group''s explanation, so every screen shows one wording defined here. Ordered live, relative, fixed, newest first; the first row is the default, and the groups come in that order. The frame menu leaves out a fixed frame whose equals_frame_ident is set, because it shows the same years as that relative frame today; import pages show every frame.';
COMMENT ON COLUMN public.time_frame.name IS 'The name shown to users, stating the kind of frame: Live frame (YYYY), Previous frame (YYYY) or Fixed frame (YYYY).';
COMMENT ON COLUMN public.time_frame."group" IS 'The heading the frame is listed under: Relative frames for the live and the previous frame, which move with the calendar on 1 January; Fixed frames for the closed years, which never move. Grouping by whether a frame moves tells the user what a recurring import job on it does.';
COMMENT ON COLUMN public.time_frame.group_explanation IS 'The explanation of the group shown by the (i) beside its heading, defined here with the names so the app keeps no copy.';

END;
