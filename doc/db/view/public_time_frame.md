```sql
                                                                                                                                                                        View "public.time_frame"
       Column       |      Type       | Collation | Nullable | Default | Storage  |                                                                                                                                     Description                                                                                                                                      
--------------------+-----------------+-----------+----------+---------+----------+--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
 ident              | text            |           |          |         | extended | The stable name of the frame: live, prev, or y_YYYY. Import jobs and saved selections refer to it; live and prev keep their ident as the calendar moves.
 kind               | time_frame_kind |           |          |         | plain    | live, relative or fixed (public.time_frame_kind).
 name               | text            |           |          |         | extended | The name shown to users, stating the kind of frame: Live frame (YYYY), Previous frame (YYYY) or Fixed frame (YYYY).
 valid_from         | date            |           |          |         | plain    | First day of the frame.
 valid_to           | date            |           |          |         | plain    | Last day of the frame, inclusive; infinity for the live frame.
 valid_on           | date            |           |          |         | plain    | The day the frame is read as of: today for the live frame, 31 December for a closed year.
 year               | integer         |           |          |         | plain    | The calendar year the frame starts in.
 equals_frame_ident | text            |           |          |         | extended | For a fixed frame, the relative frame covering the same year today (prev for the previous year), else NULL.
 group              | text            |           |          |         | extended | The heading the frame is listed under: Relative frames for the live and the previous frame, which move with the calendar on 1 January; Fixed frames for the closed years, which never move. Grouping by whether a frame moves tells the user what a recurring import job on it does.
 group_explanation  | text            |           |          |         | extended | The explanation of the group shown by the (i) beside its heading, defined here with the names so the app keeps no copy.
View definition:
 WITH today AS (
         SELECT COALESCE(NULLIF(current_setting('app.current_date'::text, true), ''::text)::date, CURRENT_DATE) AS date
        ), years AS (
         SELECT EXTRACT(year FROM today.date)::integer AS current_year
           FROM today
        ), frames AS (
         SELECT 'live'::text AS ident,
            'live'::time_frame_kind AS kind,
            format('Live frame (%s)'::text, y.current_year) AS name,
            make_date(y.current_year, 1, 1) AS valid_from,
            'infinity'::date AS valid_to,
            today.date AS valid_on,
            y.current_year AS year,
            NULL::text AS equals_frame_ident
           FROM years y
             CROSS JOIN today
        UNION ALL
         SELECT 'prev'::text AS ident,
            'relative'::time_frame_kind AS kind,
            format('Previous frame (%s)'::text, y.current_year - 1) AS name,
            make_date(y.current_year - 1, 1, 1) AS valid_from,
            make_date(y.current_year - 1, 12, 31) AS valid_to,
            make_date(y.current_year - 1, 12, 31) AS valid_on,
            y.current_year - 1 AS year,
            NULL::text AS equals_frame_ident
           FROM years y
        UNION ALL
         SELECT 'y_'::text || fy.year AS ident,
            'fixed'::time_frame_kind AS kind,
            format('Fixed frame (%s)'::text, fy.year) AS name,
            make_date(fy.year, 1, 1) AS valid_from,
            make_date(fy.year, 12, 31) AS valid_to,
            make_date(fy.year, 12, 31) AS valid_on,
            fy.year,
                CASE
                    WHEN fy.year = (y.current_year - 1) THEN 'prev'::text
                    ELSE NULL::text
                END AS equals_frame_ident
           FROM years y
             CROSS JOIN LATERAL ( SELECT ty.year
                   FROM timesegments_years ty
                  WHERE ty.year < y.current_year
                UNION
                 SELECT y.current_year - 1 AS year) fy
        )
 SELECT f.ident,
    f.kind,
    f.name,
    f.valid_from,
    f.valid_to,
    f.valid_on,
    f.year,
    f.equals_frame_ident,
    g."group",
    g.group_explanation
   FROM frames f
     CROSS JOIN LATERAL ( SELECT
                CASE
                    WHEN f.kind = 'fixed'::time_frame_kind THEN 'Fixed frames'::text
                    ELSE 'Relative frames'::text
                END AS "group",
                CASE
                    WHEN f.kind = 'fixed'::time_frame_kind THEN 'One closed year named by its number, the same year forever. Use it to look back at, or load into, that particular year. A fixed frame equal to a relative frame is listed only under the relative frame in the menu.'::text
                    ELSE 'These frames move on 1 January. Live frame is the current year onwards, as the register looks today: new imports and edits land here. Previous frame is last year, so a recurring import job on it loads last year every year.'::text
                END AS group_explanation) g
  ORDER BY f.kind, f.valid_from DESC;
Options: security_invoker=on

```

**Comment:** The time frames a user looks at the timelines through, for the current date (app.current_date, else CURRENT_DATE): the live frame (ident live), the relative frame for the previous year (ident prev) and a fixed frame per closed year (ident y_YYYY) for the previous year and every earlier year with data. Each row carries its name, its menu group and the group's explanation, so every screen shows one wording defined here. Ordered live, relative, fixed, newest first; the first row is the default, and the groups come in that order. The frame menu leaves out a fixed frame whose equals_frame_ident is set, because it shows the same years as that relative frame today; import pages show every frame.
