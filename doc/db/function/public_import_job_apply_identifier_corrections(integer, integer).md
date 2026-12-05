```sql
CREATE OR REPLACE FUNCTION public.import_job_apply_identifier_corrections(p_job_id integer, p_correction_job_id integer)
 RETURNS import_job
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_job public.import_job;
    v_correction public.import_job;
    v_rows integer[];
    v_fix record;
    v_column text;
    v_new_job public.import_job;
BEGIN
    SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = p_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_job_id;
    END IF;
    SELECT * INTO v_correction FROM public.import_job AS j WHERE j.id = p_correction_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_correction_job_id;
    END IF;
    IF v_correction.definition_snapshot->'import_definition'->>'mode' IS DISTINCT FROM 'identifier_correction' THEN
        RAISE EXCEPTION 'Job % (%) is not an identifier correction job', v_correction.id, v_correction.slug;
    END IF;
    IF v_correction.state <> 'finished' THEN
        RAISE EXCEPTION 'Identifier correction job % (%) has not finished: its stored identifiers are not all changed yet',
            v_correction.id, v_correction.slug;
    END IF;

    -- The right values: each row of the failed job a line is about, and the value it gives each identifier.
    IF to_regclass('pg_temp.aic_fix') IS NOT NULL THEN DROP TABLE aic_fix; END IF;
    EXECUTE format($$
        CREATE TEMP TABLE aic_fix ON COMMIT DROP AS
        SELECT btrim(dt.failed_row_raw)::integer AS row_id, c.value->>'code' AS code, c.value->>'new' AS new_value
          FROM public.%I AS dt, jsonb_array_elements(dt.changes) AS c(value)
         WHERE dt.action = 'use' AND NULLIF(btrim(dt.failed_row_raw), '') IS NOT NULL
    $$, v_correction.data_table_name);

    -- The rows to run again: those that failed on an identifier, and every row a right value is for.
    v_rows := ARRAY(SELECT DISTINCT r FROM unnest(public.import_job_identifier_error_rows(p_job_id)
                                                  || ARRAY(SELECT f.row_id FROM aic_fix AS f)) AS r ORDER BY r);
    IF cardinality(v_rows) = 0 THEN
        RAISE EXCEPTION 'Job % (%) has no rows that failed on an identifier, and the correction job gives it no right value',
            v_job.id, v_job.slug;
    END IF;

    v_new_job := public.import_job_clone_settings_and_upload(p_job_id, NULL, NULL, v_rows);

    -- Each right value written into the copy, in the file column the failed job read that identifier from.
    FOR v_fix IN SELECT f.row_id, f.code, f.new_value FROM aic_fix AS f ORDER BY f.row_id, f.code LOOP
        SELECT jc.column_name INTO v_column
          FROM public.import_job_column AS jc
         WHERE jc.job_id = p_job_id AND jc.data_column = v_fix.code || '_raw';
        IF v_column IS NULL THEN
            RAISE EXCEPTION 'Job % (%) has no file column for %: the right value for row % has nowhere to go',
                v_job.id, v_job.slug, v_fix.code, v_fix.row_id;
        END IF;
        EXECUTE format('UPDATE public.%I SET %I = $1 WHERE row_id = $2', v_new_job.upload_table_name, v_column)
          USING v_fix.new_value, v_fix.row_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Job % (%) has no row %: correction job % gives it a right value',
                v_job.id, v_job.slug, v_fix.row_id, v_correction.slug;
        END IF;
    END LOOP;

    UPDATE public.import_job AS j
       SET description = format('Job #%s run again with the identifier corrections of job #%s: %s',
                                v_job.id, v_correction.id, COALESCE(v_job.description, ''))
     WHERE j.id = v_new_job.id
    RETURNING * INTO v_new_job;
    RETURN v_new_job;
END;
$function$
```
