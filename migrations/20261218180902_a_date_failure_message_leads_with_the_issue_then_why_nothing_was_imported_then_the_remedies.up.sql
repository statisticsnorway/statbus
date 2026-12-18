-- tvmtk4: a date failure message leads with the issue, then why nothing was imported, then what to do.
BEGIN;

CREATE OR REPLACE FUNCTION import.job_dates_fail(job import_job)
 RETURNS text
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_column text;
    v_name text;
    v_form_count bigint;
    v_day_count bigint;
    v_form_example text;
    v_day_example text;
    v_form_counts text[] := '{}';
    v_day_counts text[] := '{}';
    v_first_form_example text;
    v_first_day_example text;
    v_form_total bigint := 0;
    v_day_total bigint := 0;
    v_parts text[] := '{}';
    v_form_example_one text;
    v_day_example_one text;
    v_first_form_example_one text;
    v_first_day_example_one text;
    v_form_names text[] := '{}';
    v_day_names text[] := '{}';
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
        v_name := import.file_column_name(job, v_column);
        EXECUTE format($$
            WITH bad AS (
                UPDATE public.%1$I AS dt
                   SET state = 'error',
                       errors = COALESCE(dt.errors, '{}'::jsonb)
                                || jsonb_build_object(%2$L, import.date_error_text(dt.%2$I, %3$L))
                 WHERE NULLIF(dt.%2$I, '') IS NOT NULL
                   AND import.parse_date(dt.%2$I, %3$L) IS NULL
                RETURNING dt.row_id, dt.%2$I AS value, import.date_in_form(dt.%2$I, %3$L) AS in_form
            )
            SELECT (SELECT COUNT(*) FROM bad WHERE NOT in_form),
                   (SELECT COUNT(*) FROM bad WHERE in_form),
                   (SELECT 'row ' || b.row_id || ' has ' || %4$L || ' ' || b.value FROM bad AS b WHERE NOT b.in_form ORDER BY b.row_id LIMIT 1),
                   (SELECT 'row ' || b.row_id || ' has ' || %4$L || ' ' || b.value FROM bad AS b WHERE b.in_form ORDER BY b.row_id LIMIT 1),
                   (SELECT 'row ' || b.row_id || ': ' || b.value FROM bad AS b WHERE NOT b.in_form ORDER BY b.row_id LIMIT 1),
                   (SELECT 'row ' || b.row_id || ' has ' || b.value FROM bad AS b WHERE b.in_form ORDER BY b.row_id LIMIT 1)
        $$, job.data_table_name, v_column, job.date_format, v_name)
        INTO v_form_count, v_day_count, v_form_example, v_day_example, v_form_example_one, v_day_example_one;
        IF v_form_count > 0 THEN
            v_form_counts := v_form_counts || (v_name || ' (' || v_form_count || ')');
            v_form_names := v_form_names || v_name;
            v_form_total := v_form_total + v_form_count;
            v_first_form_example := COALESCE(v_first_form_example, v_form_example);
            v_first_form_example_one := COALESCE(v_first_form_example_one, v_form_example_one);
        END IF;
        IF v_day_count > 0 THEN
            v_day_counts := v_day_counts || (v_name || ' (' || v_day_count || ')');
            v_day_names := v_day_names || v_name;
            v_day_total := v_day_total + v_day_count;
            v_first_day_example := COALESCE(v_first_day_example, v_day_example);
            v_first_day_example_one := COALESCE(v_first_day_example_one, v_day_example_one);
        END IF;
    END LOOP;

    IF v_form_total + v_day_total = 0 THEN
        RETURN NULL;
    END IF;
    -- Three lines: the issue, then why nothing was imported, then what to do. One column is named alone
    -- with its example row; several are each named with their count, and the example names its column.
    IF v_form_total > 0 THEN
        v_parts := v_parts || format('%s %s in %s %s not in the form %s, for example %s.',
            v_form_total, CASE WHEN v_form_total = 1 THEN 'date' ELSE 'dates' END,
            CASE WHEN cardinality(v_form_names) = 1 THEN v_form_names[1] ELSE array_to_string(v_form_counts, ', ') END,
            CASE WHEN v_form_total = 1 THEN 'is' ELSE 'are' END, job.date_format,
            CASE WHEN cardinality(v_form_names) = 1 THEN v_first_form_example_one ELSE v_first_form_example END);
    END IF;
    IF v_day_total > 0 THEN
        v_parts := v_parts || format('%s %s in %s %s%s%s.',
            v_day_total, CASE WHEN v_day_total = 1 THEN 'date' ELSE 'dates' END,
            CASE WHEN cardinality(v_day_names) = 1 THEN v_day_names[1] ELSE array_to_string(v_day_counts, ', ') END,
            CASE WHEN v_day_total = 1 THEN 'is not a real day' ELSE 'are not real days' END,
            CASE WHEN v_day_total = 1 THEN ': ' ELSE ', for example ' END,
            CASE WHEN cardinality(v_day_names) = 1 THEN v_first_day_example_one ELSE v_first_day_example END);
    END IF;
    IF v_form_total > 0 THEN
        RETURN format(E'%s\nWhen one date is in another form, the others may be read wrong too, so nothing was imported.\nWrite the dates in your file as %s, or choose your file''s date format under Advanced on the upload page, and import again.',
            array_to_string(v_parts, ' '), job.date_format);
    END IF;
    RETURN format(E'%s\nNothing was imported.\nCorrect %s in your file and import again.',
        array_to_string(v_parts, ' '), CASE WHEN v_day_total = 1 THEN 'it' ELSE 'them' END);
END;
$function$
;

COMMENT ON FUNCTION import.job_dates_fail(public.import_job) IS
'Reads every date cell of the job''s whole file in the job''s form (import.parse_date). Each cell that does not parse marks its row an error naming the value and the form (import.date_error_text). Returns the job''s failure message, or NULL when every date parses. The message leads with the issue (how many dates, in which file columns, with each column''s count when there are several, and one example row), then the consequence (nothing was imported, and for a date in another form why the other dates are suspect), on three lines (issue, consequence, remedies, separated by a newline, which the app keeps), then the remedies: write the dates in the job''s form or choose the file''s form under Advanced; a day that does not exist is corrected in the file.';

END;
