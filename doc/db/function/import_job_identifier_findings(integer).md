```sql
CREATE OR REPLACE FUNCTION import.job_identifier_findings(p_job_id integer)
 RETURNS TABLE(row_id integer, code text, type_id integer, type_priority integer, value text, held_by_type statistical_unit_type, held_by_id integer)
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
        SELECT dt.row_id, %1$L::text AS code, %2$s::integer AS type_id, %3$s::integer AS type_priority,
               dt.%4$I::text AS value
          FROM public.%5$I AS dt
         WHERE dt.state = 'error' AND NULLIF(dt.%4$I, '') IS NOT NULL$$,
            eit.code /* %1$L */, eit.id /* %2$s */, eit.priority /* %3$s */,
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
        SELECT g.row_id, g.code, g.type_id, g.type_priority, g.value,
               import.identifier_unit_type(ei), import.identifier_unit_id(ei)
          FROM (%1$s) AS g
          LEFT JOIN public.external_ident AS ei
                 ON ei.type_id = g.type_id AND ei.ident = g.value AND ei.shape = 'regular'
    $$, v_given /* %1$s */);
END;
$function$
```
