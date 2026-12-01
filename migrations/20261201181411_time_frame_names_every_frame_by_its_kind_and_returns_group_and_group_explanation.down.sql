BEGIN;

DROP VIEW public.time_frame;

CREATE VIEW public.time_frame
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
    SELECT 'prev',
           'relative',
           format('Previous frame (%s)', y.current_year - 1),
           make_date(y.current_year - 1, 1, 1),
           make_date(y.current_year - 1, 12, 31),
           make_date(y.current_year - 1, 12, 31),
           y.current_year - 1,
           NULL
    FROM years AS y
    UNION ALL
    SELECT 'y_' || fy.year,
           'fixed',
           format('Frame %s', fy.year),
           make_date(fy.year, 1, 1),
           make_date(fy.year, 12, 31),
           make_date(fy.year, 12, 31),
           fy.year,
           CASE WHEN fy.year = y.current_year - 1 THEN 'prev' END
    FROM years AS y
    CROSS JOIN LATERAL (
        -- The previous year always, and every earlier year with data.
        SELECT ty.year FROM public.timesegments_years AS ty WHERE ty.year < y.current_year
        UNION
        SELECT y.current_year - 1
    ) AS fy
)
SELECT ident, kind, name, valid_from, valid_to, valid_on, year, equals_frame_ident
FROM frames
ORDER BY kind, valid_from DESC;

GRANT SELECT ON public.time_frame TO authenticated, regular_user, admin_user;

COMMENT ON VIEW public.time_frame IS
'The time frames a user looks at the timelines through, for the current date (app.current_date, else CURRENT_DATE): the live frame (ident live), the relative frame for the previous year (ident prev) and a fixed frame per closed year (ident y_YYYY) for the previous year and every earlier year with data. Ordered live, relative, fixed, newest first; the first row is the default. The frame menu leaves out a fixed frame whose equals_frame_ident is set, because it shows the same years as that relative frame today; import pages show every frame.';
COMMENT ON COLUMN public.time_frame.ident IS 'The stable name of the frame: live, prev, or y_YYYY. Import jobs and saved selections refer to it; live and prev keep their ident as the calendar moves.';
COMMENT ON COLUMN public.time_frame.kind IS 'live, relative or fixed (public.time_frame_kind).';
COMMENT ON COLUMN public.time_frame.name IS 'The name shown to users: Live frame (YYYY), Previous frame (YYYY) or Frame YYYY.';
COMMENT ON COLUMN public.time_frame.valid_from IS 'First day of the frame.';
COMMENT ON COLUMN public.time_frame.valid_to IS 'Last day of the frame, inclusive; infinity for the live frame.';
COMMENT ON COLUMN public.time_frame.valid_on IS 'The day the frame is read as of: today for the live frame, 31 December for a closed year.';
COMMENT ON COLUMN public.time_frame.year IS 'The calendar year the frame starts in.';
COMMENT ON COLUMN public.time_frame.equals_frame_ident IS 'For a fixed frame, the relative frame covering the same year today (prev for the previous year), else NULL.';

END;
