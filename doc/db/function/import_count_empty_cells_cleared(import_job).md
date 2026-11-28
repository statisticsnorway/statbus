```sql
CREATE OR REPLACE FUNCTION import.count_empty_cells_cleared(job import_job)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_mode public.import_mode := (job.definition_snapshot->'import_definition'->>'mode')::public.import_mode;
    v_target regclass;
    v_id_column text;
    v_clear_raw text[] := import.empty_cell_clear_columns(job);
    v_parts text;
    v_count integer;
BEGIN
    IF v_mode = 'legal_unit' THEN
        v_target := 'public.legal_unit'; v_id_column := 'legal_unit_id';
    ELSIF v_mode IN ('establishment_formal', 'establishment_informal') THEN
        v_target := 'public.establishment'; v_id_column := 'establishment_id';
    ELSE
        RETURN 0;
    END IF;

    SELECT string_agg(format($$
        SELECT count(*) FROM public.%1$I AS dt
         WHERE dt.action = 'use' AND dt.%2$I IS NOT NULL AND %3$s
           AND EXISTS (SELECT 1 FROM %4$s AS u
                        WHERE u.id = dt.%2$I AND u.%5$I IS NOT NULL
                          AND public.from_until_overlaps(u.valid_from, u.valid_until, dt.valid_from, dt.valid_until))$$,
            job.data_table_name /* %1$I */, v_id_column /* %2$I */,
            (SELECT string_agg(format('dt.%I IS NULL', r), ' AND ') FROM jsonb_array_elements_text(c.value) AS r) /* %3$s */,
            v_target /* %4$s */, c.key /* %5$I */), ' UNION ALL ')
      INTO v_parts
      FROM jsonb_each(import.clearable_unit_columns(v_target)) AS c
     WHERE EXISTS (SELECT 1 FROM jsonb_array_elements_text(c.value) AS r WHERE r = ANY (v_clear_raw));

    IF v_parts IS NULL THEN
        RETURN 0;
    END IF;
    EXECUTE format('SELECT COALESCE(sum(n), 0)::integer FROM (%s) AS parts(n)', v_parts) INTO v_count;
    RETURN v_count;
END;
$function$
```
