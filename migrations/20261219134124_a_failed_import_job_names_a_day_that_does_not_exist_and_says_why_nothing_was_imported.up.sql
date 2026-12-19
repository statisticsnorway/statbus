-- tvmtk4: a failed import job names a well-formed day that does not exist (2010-02-31) as such,
-- says in one sentence why the whole job is refused, points to Advanced only when a date is in
-- another form, and names each column as the file does. Error downloads read the same plain text.
BEGIN;

CREATE FUNCTION import.date_in_form(p_text text, p_format public.import_date_format)
RETURNS boolean
LANGUAGE sql
IMMUTABLE STRICT
AS $date_in_form$
    SELECT p_text ~ CASE p_format
        WHEN 'YYYY-MM-DD' THEN '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        WHEN 'DD.MM.YYYY' THEN '^[0-9]{2}\.[0-9]{2}\.[0-9]{4}$'
        WHEN 'DD/MM/YYYY' THEN '^[0-9]{2}/[0-9]{2}/[0-9]{4}$'
        WHEN 'MM/DD/YYYY' THEN '^[0-9]{2}/[0-9]{2}/[0-9]{4}$'
    END;
$date_in_form$;
COMMENT ON FUNCTION import.date_in_form(text, public.import_date_format) IS
'Whether p_text has the shape of the form p_format (digits and separators), whether or not it is a real day. A cell in the form that import.parse_date cannot read is a day that does not exist, such as 2010-02-31.';

CREATE OR REPLACE FUNCTION import.date_error_text(p_text text, p_format public.import_date_format)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $function$
    SELECT CASE WHEN import.date_in_form(p_text, p_format)
                THEN p_text || ' is not a real day'
                ELSE p_text || ' is not a date in the form ' || p_format::text END;
$function$;
COMMENT ON FUNCTION import.date_error_text(text, public.import_date_format) IS
'What a row''s error says of a date cell that import.parse_date cannot read in the job''s form: a cell in the form names a day that does not exist ("2010-02-31 is not a real day"); any other names the value and the form.';

CREATE FUNCTION import.file_column_name(job public.import_job, p_data_column text)
RETURNS text
LANGUAGE sql
STABLE
AS $file_column_name$
    SELECT COALESCE(
        (SELECT m->'source_column'->>'column_name'
           FROM jsonb_array_elements(job.definition_snapshot->'import_mapping_list') AS l(m)
          WHERE m->'target_data_column'->>'column_name' = p_data_column
            AND m->'source_column'->>'column_name' IS NOT NULL
          LIMIT 1),
        regexp_replace(p_data_column, '_raw$', ''));
$file_column_name$;
COMMENT ON FUNCTION import.file_column_name(public.import_job, text) IS
'The name the file uses for a data column of the job (its source column in the job''s mapping, such as fødselsdato for birth_date_raw), so messages and downloads speak of the file''s own columns; the data column without _raw when the mapping has none. The database keeps errors and warnings keyed by data column.';

CREATE FUNCTION import.issues_text(p_issues jsonb, job public.import_job)
RETURNS text
LANGUAGE sql
STABLE
AS $issues_text$
    SELECT COALESCE(string_agg(import.file_column_name(job, i.key) || ': ' || COALESCE(NULLIF(i.value, ''), 'missing'), '; ' ORDER BY i.key), '')
      FROM jsonb_each_text(COALESCE(p_issues, '{}'::jsonb)) AS i(key, value);
$issues_text$;
COMMENT ON FUNCTION import.issues_text(jsonb, public.import_job) IS
'A row''s errors or warnings as plain text for a download: each as "column: what is wrong" under the file''s own column name (import.file_column_name), joined by "; "; an empty value reads "missing"; no issues give an empty text.';

CREATE OR REPLACE FUNCTION import.job_dates_fail(job public.import_job)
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
                   (SELECT 'row ' || b.row_id || ' has ' || %4$L || ' ' || b.value FROM bad AS b WHERE b.in_form ORDER BY b.row_id LIMIT 1)
        $$, job.data_table_name, v_column, job.date_format, v_name)
        INTO v_form_count, v_day_count, v_form_example, v_day_example;
        IF v_form_count > 0 THEN
            v_form_counts := v_form_counts || (v_name || ' ' || v_form_count);
            v_form_total := v_form_total + v_form_count;
            v_first_form_example := COALESCE(v_first_form_example, v_form_example);
        END IF;
        IF v_day_count > 0 THEN
            v_day_counts := v_day_counts || (v_name || ' ' || v_day_count);
            v_day_total := v_day_total + v_day_count;
            v_first_day_example := COALESCE(v_first_day_example, v_day_example);
        END IF;
    END LOOP;

    IF v_form_total + v_day_total = 0 THEN
        RETURN NULL;
    END IF;
    IF v_form_total > 0 THEN
        v_parts := v_parts || format('%s %s not in the form %s (%s), for example %s',
            v_form_total, CASE WHEN v_form_total = 1 THEN 'date is' ELSE 'dates are' END, job.date_format,
            array_to_string(v_form_counts, ', '), v_first_form_example);
    END IF;
    IF v_day_total > 0 THEN
        v_parts := v_parts || format('%s %s (%s), for example %s',
            v_day_total, CASE WHEN v_day_total = 1 THEN 'date is not a real day' ELSE 'dates are not real days' END,
            array_to_string(v_day_counts, ', '), v_first_day_example);
    END IF;
    RETURN format('Nothing was imported: %s. When a date can''t be read for certain, nothing is imported, so no wrong date is stored. %s',
        array_to_string(v_parts, '; '),
        CASE WHEN v_form_total > 0
             THEN 'Switch the upload to Advanced, choose the date format your file uses, and import again.'
             ELSE 'Correct the dates in the file and import again.' END);
END;
$function$;

END;
