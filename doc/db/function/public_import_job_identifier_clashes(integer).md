```sql
CREATE OR REPLACE FUNCTION public.import_job_identifier_clashes(p_job_id integer)
 RETURNS TABLE(row_id integer, unit_type statistical_unit_type, unit_id integer, name text, identifiers jsonb, clashes jsonb)
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_job public.import_job;
    v_given text;
BEGIN
    SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = p_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_job_id;
    END IF;
    IF v_job.data_table_name IS NULL OR to_regclass(format('public.%I', v_job.data_table_name)) IS NULL
       OR v_job.definition_snapshot->'import_definition'->>'mode' = 'identifier_correction' THEN
        RETURN;
    END IF;

    -- Each regular identifier a failed row gives: one SELECT per type whose column the data table has.
    SELECT string_agg(format($$
        SELECT dt.row_id, %1$L::text AS code, %2$s::integer AS type_priority, %3$s::integer AS type_id,
               dt.%4$I::text AS value
          FROM public.%5$I AS dt
         WHERE dt.state = 'error' AND NULLIF(dt.%4$I, '') IS NOT NULL$$,
            eit.code /* %1$L */, eit.priority /* %2$s */, eit.id /* %3$s */,
            eit.code || '_raw' /* %4$I */, v_job.data_table_name /* %5$I */), ' UNION ALL ')
      INTO v_given
      FROM public.external_ident_type_enabled AS eit
     WHERE eit.shape = 'regular'
       AND EXISTS (SELECT 1 FROM pg_catalog.pg_attribute AS a
                    WHERE a.attrelid = format('public.%I', v_job.data_table_name)::regclass
                      AND a.attname = eit.code || '_raw' AND a.attnum > 0 AND NOT a.attisdropped);
    IF v_given IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY EXECUTE format($$
        WITH given AS (%1$s),
        resolved AS (
            SELECT g.row_id, g.code, g.type_priority, g.type_id, g.value,
                   import.identifier_unit_type(ei) AS held_by_type, import.identifier_unit_id(ei) AS held_by_id
              FROM given AS g
              LEFT JOIN public.external_ident AS ei
                     ON ei.type_id = g.type_id AND ei.ident = g.value AND ei.shape = 'regular'
        ),
        -- Each unit the row finds: a row whose identifiers find two units is a line about each of them,
        -- so the person decides about one unit at a time.
        anchor AS (
            SELECT DISTINCT r.row_id, r.held_by_type AS unit_type, r.held_by_id AS unit_id
              FROM resolved AS r
             WHERE r.held_by_id IS NOT NULL
        ),
        judged AS (
            SELECT r.row_id, r.code, r.type_priority, r.value, a.unit_type, a.unit_id, stored.ident::text AS stored,
                   -- A clash: the value names another unit, or the unit has another value of the type.
                   CASE WHEN r.held_by_id IS NOT NULL
                        THEN (r.held_by_type, r.held_by_id) IS DISTINCT FROM (a.unit_type, a.unit_id)
                        ELSE stored.ident IS NOT NULL AND stored.ident::text <> r.value
                   END AS clash
              FROM resolved AS r
              JOIN anchor AS a ON a.row_id = r.row_id
              LEFT JOIN public.external_ident AS stored
                     ON stored.type_id = r.type_id AND stored.shape = 'regular'
                    AND import.identifier_unit_type(stored) = a.unit_type
                    AND import.identifier_unit_id(stored) = a.unit_id
        )
        SELECT j.row_id, j.unit_type, j.unit_id, import.unit_name(j.unit_type, j.unit_id),
               COALESCE(jsonb_object_agg(j.code, j.value) FILTER (WHERE NOT j.clash), '{}'::jsonb),
               jsonb_object_agg(j.code, jsonb_build_object('existing', j.stored, 'upload', j.value)) FILTER (WHERE j.clash)
          FROM judged AS j
         GROUP BY j.row_id, j.unit_type, j.unit_id
        HAVING bool_or(j.clash)
         ORDER BY j.row_id, min(j.type_priority) FILTER (WHERE NOT j.clash) NULLS LAST, j.unit_id
    $$, v_given /* %1$s */);
END;
$function$
```
