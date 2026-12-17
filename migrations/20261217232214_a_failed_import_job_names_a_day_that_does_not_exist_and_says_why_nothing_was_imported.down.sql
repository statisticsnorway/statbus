BEGIN;

CREATE OR REPLACE FUNCTION import.date_error_text(p_text text, p_format import_date_format)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT p_text || ' is not a date in the form ' || p_format::text;
$function$
;

CREATE OR REPLACE FUNCTION import.job_dates_fail(job import_job)
 RETURNS text
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_column text;
    v_bad_count bigint;
    v_counts text[] := '{}';
    v_example text;
    v_first_example text;
    v_total bigint := 0;
BEGIN
    -- The file's date columns: each source column X_raw whose step stores X as a DATE.
    FOR v_column IN
        SELECT src.c->>'column_name'
          FROM jsonb_array_elements(job.definition_snapshot->'import_data_column_list') AS src(c)
         WHERE src.c->>'purpose' = 'source_input'
           AND EXISTS (SELECT 1 FROM jsonb_array_elements(job.definition_snapshot->'import_data_column_list') AS typed(c)
                        WHERE typed.c->>'step_id' = src.c->>'step_id'
                          AND typed.c->>'purpose' = 'internal'
                          AND upper(typed.c->>'column_type') = 'DATE'
                          AND typed.c->>'column_name' || '_raw' = src.c->>'column_name')
         GROUP BY 1
         ORDER BY min((src.c->>'priority')::int), 1
    LOOP
        EXECUTE format($$
            WITH bad AS (
                UPDATE public.%1$I AS dt
                   SET state = 'error',
                       errors = COALESCE(dt.errors, '{}'::jsonb)
                                || jsonb_build_object(%2$L, import.date_error_text(dt.%2$I, %3$L))
                 WHERE NULLIF(dt.%2$I, '') IS NOT NULL
                   AND import.parse_date(dt.%2$I, %3$L) IS NULL
                RETURNING dt.row_id, dt.%2$I AS value
            )
            SELECT (SELECT COUNT(*) FROM bad),
                   (SELECT 'row ' || b.row_id || ' has ' || %4$L || ' ' || b.value FROM bad AS b ORDER BY b.row_id LIMIT 1)
        $$, job.data_table_name, v_column, job.date_format, regexp_replace(v_column, '_raw$', ''))
        INTO v_bad_count, v_example;
        IF v_bad_count > 0 THEN
            v_counts := v_counts || (regexp_replace(v_column, '_raw$', '') || ' ' || v_bad_count);
            v_total := v_total + v_bad_count;
            v_first_example := COALESCE(v_first_example, v_example);
        END IF;
    END LOOP;

    IF v_total = 0 THEN
        RETURN NULL;
    END IF;
    RETURN format('Nothing was imported: %s %s not in the form %s (%s). For example %s. Choose the date format your file uses and import again.',
        v_total, CASE WHEN v_total = 1 THEN 'date is' ELSE 'dates are' END, job.date_format,
        array_to_string(v_counts, ', '), v_first_example);
END;
$function$
;

COMMENT ON FUNCTION import.date_error_text(text, public.import_date_format) IS
'What a row''s error says of a date cell that does not parse in the job''s form: the value and the form.';

DROP FUNCTION import.issues_text(jsonb, public.import_job);
DROP FUNCTION import.file_column_name(public.import_job, text);
DROP FUNCTION import.date_in_form(text, public.import_date_format);

END;
