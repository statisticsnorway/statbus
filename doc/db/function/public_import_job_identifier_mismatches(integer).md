```sql
CREATE OR REPLACE FUNCTION public.import_job_identifier_mismatches(p_job_id integer)
 RETURNS TABLE(row_id integer, unit_type statistical_unit_type, unit_id integer, name text, identifiers jsonb, mismatches jsonb)
 LANGUAGE sql
 STABLE
AS $function$
    WITH finding AS (
        SELECT * FROM import.job_identifier_findings(p_job_id)
    ),
    -- The one unit the row's identifiers find. A row whose identifiers find two units is an
    -- Identifier conflict (public.import_job_identifier_conflicts), not a mismatch.
    found AS (
        SELECT f.row_id, min(f.held_by_type::text)::public.statistical_unit_type AS unit_type, min(f.held_by_id) AS unit_id
          FROM finding AS f
         WHERE f.held_by_id IS NOT NULL
         GROUP BY f.row_id
        HAVING count(DISTINCT (f.held_by_type, f.held_by_id)) = 1
    ),
    judged AS (
        SELECT f.row_id, f.code, f.value, u.unit_type, u.unit_id, stored.ident::text AS stored,
               -- A mismatch: a value that finds no unit, where the unit has another value of the type.
               f.held_by_id IS NULL AND stored.ident IS NOT NULL AND stored.ident::text <> f.value AS mismatch
          FROM finding AS f
          JOIN found AS u ON u.row_id = f.row_id
          LEFT JOIN public.external_ident AS stored
                 ON stored.type_id = f.type_id AND stored.shape = 'regular'
                AND import.identifier_unit_type(stored) = u.unit_type
                AND import.identifier_unit_id(stored) = u.unit_id
    )
    SELECT j.row_id, j.unit_type, j.unit_id, import.unit_name(j.unit_type, j.unit_id),
           COALESCE(jsonb_object_agg(j.code, j.value) FILTER (WHERE NOT j.mismatch), '{}'::jsonb),
           jsonb_object_agg(j.code, jsonb_build_object('existing', j.stored, 'upload', j.value)) FILTER (WHERE j.mismatch)
      FROM judged AS j
     GROUP BY j.row_id, j.unit_type, j.unit_id
    HAVING bool_or(j.mismatch)
     ORDER BY j.row_id;
$function$
```
