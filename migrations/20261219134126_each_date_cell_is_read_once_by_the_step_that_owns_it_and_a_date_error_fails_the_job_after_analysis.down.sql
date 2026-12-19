BEGIN;

CREATE FUNCTION import.job_dates_fail(job public.import_job)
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

COMMENT ON FUNCTION import.job_dates_fail(public.import_job) IS 'Reads every date cell of the job''s whole file in the job''s form (import.parse_date). Each cell that does not parse marks its row an error naming the value and the form (import.date_error_text). Returns the job''s failure message, or NULL when every date parses. The message leads with the issue (how many dates, in which file columns, with each column''s count when there are several, and one example row), then the consequence (nothing was imported, and for a date in another form why the other dates are suspect), on three lines (issue, consequence, remedies, separated by a newline, which the app keeps), then the remedies: write the dates in the job''s form or choose the file''s form under Advanced; a day that does not exist is corrected in the file.';

CREATE OR REPLACE PROCEDURE admin.import_job_process(IN job_id integer, INOUT p_info jsonb DEFAULT NULL::jsonb)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    job public.import_job;
    next_state public.import_job_state;
    should_reschedule BOOLEAN := FALSE;
    -- Baseline captures for delta reporting
    v_old_state public.import_job_state;
    v_error_count_before integer;
    v_warning_count_before integer;
    -- The job user's database role (auth.user.email); the analysis and processing phases run as it.
    -- NULL for a job made without a user (as postgres, e.g. by a script): its phases run as the caller.
    v_job_user_role text;
    -- The role the caller ran as ('none' for the worker, which is postgres); restored after each phase.
    v_caller_role text := current_setting('role');
BEGIN
    -- The job's row is locked before any of its tables, the order a DELETE of the job takes them
    -- (the row, then admin.import_job_cleanup drops the tables). A delete of a running job then
    -- waits for this step's commit instead of deadlocking with it (ppy1eb).
    SELECT * INTO job FROM public.import_job WHERE id = job_id FOR NO KEY UPDATE;
    IF NOT FOUND THEN
        -- The job was deleted after this task was queued: nothing is left to do.
        RAISE DEBUG '[Job %] Deleted before its task ran; nothing to do.', job_id;
        RETURN;
    END IF;

    -- Capture baseline for delta calculation
    v_old_state := job.state;
    v_error_count_before := COALESCE(job.error_count, 0);
    v_warning_count_before := COALESCE(job.warning_count, 0);

    SELECT u.email INTO v_job_user_role FROM auth.user AS u WHERE u.id = job.user_id;

    RAISE DEBUG '[Job %] Processing job in state: %', job_id, job.state;

    IF job.state NOT IN ('waiting_for_review', 'approved', 'rejected') THEN
        PERFORM id FROM public.import_job
        WHERE state = 'waiting_for_review'
          AND id <> job_id
        LIMIT 1;
        IF FOUND THEN
            RAISE DEBUG '[Job %] Blocked: another job is waiting_for_review. Will resume when review resolves.', job_id;
            RETURN;
        END IF;
    END IF;

    CASE job.state
        WHEN 'waiting_for_upload' THEN
            RAISE DEBUG '[Job %] Waiting for upload.', job_id;
            should_reschedule := FALSE;

        WHEN 'upload_completed' THEN
            RAISE DEBUG '[Job %] Transitioning to preparing_data.', job_id;
            job := admin.import_job_set_state(job, 'preparing_data');
            should_reschedule := TRUE;

        WHEN 'preparing_data' THEN
            DECLARE
                v_data_row_count BIGINT;
                v_dates_failure TEXT;
                v_date_error_count INTEGER;
            BEGIN
                RAISE DEBUG '[Job %] Calling import_job_prepare.', job_id;
                PERFORM admin.import_job_prepare(job);

                EXECUTE format('SELECT COUNT(*) FROM public.%I', job.data_table_name) INTO v_data_row_count;

                UPDATE public.import_job
                SET
                    total_rows = v_data_row_count,
                    total_analysis_steps_weighted = v_data_row_count * max_analysis_priority
                WHERE id = job.id
                RETURNING * INTO job;

                RAISE DEBUG '[Job %] Recounted total_rows to % and updated total_analysis_steps_weighted.', job.id, job.total_rows;

                RAISE DEBUG '[Job %] Assigning batch_seq and transitioning rows to analysing in table %', job_id, job.data_table_name;
                PERFORM admin.import_job_assign_batch_seq(job.data_table_name, job.analysis_batch_size, FALSE, 'analysing'::public.import_data_state);

                RAISE DEBUG '[Job %] Running ANALYZE on data table %', job_id, job.data_table_name;
                EXECUTE format('ANALYZE public.%I', job.data_table_name);

                -- Every date cell of the whole file is read in the job's one format before any
                -- analysis step (import.job_dates_fail): one that does not parse fails the job.
                -- Runs each time the job is prepared, so a job prepared again is scanned again.
                v_dates_failure := import.job_dates_fail(job);
                IF v_dates_failure IS NOT NULL THEN
                    EXECUTE format($$SELECT COUNT(*) FROM public.%I WHERE state = 'error'$$, job.data_table_name)
                    INTO v_date_error_count;
                    UPDATE public.import_job
                    -- A job's error is JSON; its "error" is the message shown (JobErrorDisplay).
                    SET error = jsonb_build_object('error', v_dates_failure)::text, error_count = v_date_error_count, state = 'failed'
                    WHERE id = job.id
                    RETURNING * INTO job;
                    should_reschedule := FALSE;
                ELSE
                    job := admin.import_job_set_state(job, 'analysing_data');
                    should_reschedule := TRUE;
                END IF;
            END;

        WHEN 'analysing_data' THEN
            DECLARE
                v_completed_steps_weighted BIGINT;
                v_old_step_code TEXT;
                v_error_count INTEGER;
                v_warning_count INTEGER;
            BEGIN
                RAISE DEBUG '[Job %] Starting analysis phase.', job_id;

                v_old_step_code := job.current_step_code;

                -- The phase writes as the job user's role, so auth.uid() stamps edit_by_user_id with
                -- the real writer and RLS applies as for that user. SET LOCAL ROLE gives stamping and
                -- RLS, not containment: session_user stays postgres, so code under the role could
                -- RESET ROLE or SET ROLE back. Bookkeeping around the phase runs as the caller (postgres).
                IF v_job_user_role IS NOT NULL THEN
                    PERFORM set_config('role', v_job_user_role, true); -- SET LOCAL ROLE
                END IF;
                should_reschedule := admin.import_job_analysis_phase(job);
                PERFORM set_config('role', v_caller_role, true); -- RESET ROLE, to the caller's role

                SELECT * INTO job FROM public.import_job WHERE id = job.id;

                IF job.max_analysis_priority IS NOT NULL AND (
                    job.current_step_code IS DISTINCT FROM v_old_step_code
                    OR NOT should_reschedule
                ) THEN
                    EXECUTE format($$ SELECT COALESCE(SUM(last_completed_priority), 0) FROM public.%I WHERE state IN ('analysing', 'analysed', 'error') $$,
                        job.data_table_name)
                    INTO v_completed_steps_weighted;

                    UPDATE public.import_job
                    SET completed_analysis_steps_weighted = v_completed_steps_weighted
                    WHERE id = job.id;

                    RAISE DEBUG '[Job %] Recounted progress (step changed or phase complete): completed_analysis_steps_weighted=%', job.id, v_completed_steps_weighted;
                END IF;

                IF job.error IS NOT NULL THEN
                    RAISE WARNING '[Job %] Error detected during analysis phase: %. Transitioning to finished.', job_id, job.error;
                    job := admin.import_job_set_state(job, 'finished');
                    should_reschedule := FALSE;
                ELSIF NOT should_reschedule THEN
                    EXECUTE format($$
                      SELECT
                        COUNT(*) FILTER (WHERE state = 'error'),
                        COUNT(*) FILTER (WHERE action = 'use' AND warnings IS NOT NULL AND warnings <> '{}'::jsonb)
                      FROM public.%I
                    $$, job.data_table_name) INTO v_error_count, v_warning_count;

                    UPDATE public.import_job
                    SET error_count = v_error_count, warning_count = v_warning_count,
                        empty_cells_cleared_count = import.count_empty_cells_cleared(job)
                    WHERE id = job.id;

                    RAISE DEBUG '[Job %] Analysis complete. error_count=%, warning_count=%', job.id, v_error_count, v_warning_count;

                    IF job.review = 'always'
                       OR (job.review = 'if_errors' AND v_error_count > 0)
                       OR (job.review = 'if_warnings_or_errors' AND (v_error_count > 0 OR v_warning_count > 0))
                    THEN
                        RAISE DEBUG '[Job %] Updating data rows from analysing to analysed in table % for review', job_id, job.data_table_name;
                        EXECUTE format($$UPDATE public.%I SET state = %L WHERE state = %L AND action = 'use'$$, job.data_table_name, 'analysed'::public.import_data_state, 'analysing'::public.import_data_state);
                        job := admin.import_job_set_state(job, 'waiting_for_review');
                        RAISE DEBUG '[Job %] Analysis complete, waiting for review.', job_id;
                    ELSE
                        RAISE DEBUG '[Job %] Assigning batch_seq and transitioning rows to processing in table %', job_id, job.data_table_name;
                        PERFORM admin.import_job_assign_batch_seq(job.data_table_name, job.processing_batch_size, TRUE, 'processing'::public.import_data_state, TRUE);

                        RAISE DEBUG '[Job %] Running ANALYZE on data table %', job_id, job.data_table_name;
                        EXECUTE format('ANALYZE public.%I', job.data_table_name);

                        job := admin.import_job_set_state(job, 'processing_data');
                        RAISE DEBUG '[Job %] Analysis complete, proceeding to processing.', job_id;
                        should_reschedule := TRUE;
                    END IF;
                END IF;
            END;

        WHEN 'waiting_for_review' THEN
            RAISE DEBUG '[Job %] Waiting for user review.', job_id;
            should_reschedule := FALSE;

        WHEN 'approved' THEN
            DECLARE
                v_held_back_warning_row_count INTEGER := 0;
            BEGIN
                RAISE DEBUG '[Job %] Approved (%), transitioning to processing_data.', job_id, job.approved_rows;
                -- Approved for its OK rows only (public.import_job.approved_rows): the analysed rows
                -- with a warning are held back, so they can be fixed and loaded again. A held-back
                -- row has action hold (public.import_row_action_type) and stays analysed, in no
                -- batch (the processing steps work on a batch_seq), with its warnings and no error.
                IF job.approved_rows = 'ok' THEN
                    EXECUTE format($$
                        UPDATE public.%I
                        SET action = 'hold', batch_seq = NULL
                        WHERE state = 'analysed' AND action = 'use'
                          AND warnings IS NOT NULL AND warnings <> '{}'::jsonb
                    $$, job.data_table_name);
                    GET DIAGNOSTICS v_held_back_warning_row_count = ROW_COUNT;
                END IF;
                UPDATE public.import_job
                SET held_back_warning_row_count = v_held_back_warning_row_count
                WHERE id = job.id
                RETURNING * INTO job;
                RAISE DEBUG '[Job %] Assigning batch_seq and transitioning rows to processing in table % after approval', job_id, job.data_table_name;
                PERFORM admin.import_job_assign_batch_seq(job.data_table_name, job.processing_batch_size, TRUE, 'processing'::public.import_data_state, TRUE);

                RAISE DEBUG '[Job %] Running ANALYZE on data table %', job_id, job.data_table_name;
                EXECUTE format('ANALYZE public.%I', job.data_table_name);

                job := admin.import_job_set_state(job, 'processing_data');
                should_reschedule := TRUE;
            END;

        WHEN 'rejected' THEN
            RAISE DEBUG '[Job %] Rejected, transitioning to finished.', job_id;
            job := admin.import_job_set_state(job, 'finished');
            should_reschedule := FALSE;

        WHEN 'processing_data' THEN
            BEGIN
                RAISE DEBUG '[Job %] Starting processing phase.', job_id;

                -- As the job user's role: stamping and RLS, not containment (see the analysis phase).
                IF v_job_user_role IS NOT NULL THEN
                    PERFORM set_config('role', v_job_user_role, true); -- SET LOCAL ROLE
                END IF;
                should_reschedule := admin.import_job_processing_phase(job);
                PERFORM set_config('role', v_caller_role, true); -- RESET ROLE, to the caller's role

                SELECT * INTO job FROM public.import_job WHERE id = job.id;

                RAISE DEBUG '[Job %] Processing phase batch complete. imported_rows: %', job.id, job.imported_rows;

                IF job.error IS NOT NULL THEN
                    RAISE WARNING '[Job %] Error detected during processing phase: %. Job already transitioned to finished.', job.id, job.error;
                    should_reschedule := FALSE;
                ELSIF NOT should_reschedule THEN
                    job := admin.import_job_set_state(job, 'finished');
                    RAISE DEBUG '[Job %] Processing complete, transitioning to finished.', job_id;
                END IF;
            END;

        WHEN 'finished' THEN
            RAISE DEBUG '[Job %] Already finished.', job_id;
            should_reschedule := FALSE;

        WHEN 'failed' THEN
            RAISE DEBUG '[Job %] Job has failed.', job_id;
            should_reschedule := FALSE;

        WHEN 'stopped' THEN
            -- A person stopped the job (public.import_job_stop): a step queued or waiting for the
            -- job's row before the stop committed has nothing to do.
            RAISE DEBUG '[Job %] Stopped by a person.', job_id;
            should_reschedule := FALSE;

        ELSE
            RAISE EXCEPTION 'Unexpected job state: %', job.state;
    END CASE;

    -- Info Principle: report only what THIS invocation contributed (deltas)
    SELECT * INTO job FROM public.import_job WHERE id = job_id;

    -- Always report state (non-numeric, last-value wins at parent)
    p_info := jsonb_build_object('job_state', job.state::text);

    -- Report total_rows only on the preparing_data->analysing_data transition (once per job)
    IF job.state = 'analysing_data' AND v_old_state = 'preparing_data'
       AND job.total_rows IS NOT NULL THEN
        p_info := p_info || jsonb_build_object('total_rows', job.total_rows);
    END IF;

    -- Report current_step during analysis (free from job row, differentiates children)
    IF job.current_step_code IS NOT NULL THEN
        p_info := p_info || jsonb_build_object('current_step', job.current_step_code);
    END IF;

    -- Report rows_processed at finished transition (complete summary in last step)
    IF job.state = 'finished' AND v_old_state = 'processing_data' THEN
        p_info := p_info || jsonb_build_object('rows_processed', COALESCE(job.imported_rows, 0));
    END IF;

    -- Report errors/warnings delta (set once at end of analysis)
    IF COALESCE(job.error_count, 0) > v_error_count_before THEN
        p_info := p_info || jsonb_build_object(
            'errors_found', job.error_count - v_error_count_before
        );
    END IF;
    IF COALESCE(job.warning_count, 0) > v_warning_count_before THEN
        p_info := p_info || jsonb_build_object(
            'warnings_found', job.warning_count - v_warning_count_before
        );
    END IF;

    IF should_reschedule THEN
        PERFORM admin.reschedule_import_job_process(job_id);
    END IF;
END;
$procedure$
;

COMMENT ON PROCEDURE admin.import_job_process(integer, jsonb) IS NULL;
COMMENT ON PROCEDURE import.analyse_date_consistency(integer, integer, text) IS NULL;

DROP FUNCTION import.job_date_failure_message(public.import_job);

CREATE OR REPLACE PROCEDURE import.analyse_date_consistency(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_update_count INT := 0;
    -- The keys this step owns. They are real source_input column names, so the
    -- import UI (ErrorDisplay strips the _raw suffix) shows a meaningful field label.
    -- A unit exists on [GREATEST(valid_from, birth_date), LEAST(valid_until, death_date))
    -- (public.unit_existence_from/_until): birth_date is its first day, death_date its first
    -- day gone. Each rule refuses a row in which that window is empty or that states an event
    -- outside the row, and names the columns to correct. Each cell's message (42ffhx) starts
    -- with that cell's column and value, then the reason, then the fix; the row already shows
    -- its number, name and identifiers:
    --   B birth_date >= valid_until: birth_date and the window end (valid_to);
    --   later year: birth_date in a later year than valid_from: birth_date and valid_from;
    --   E death_date <= valid_from: death_date and the window start (valid_from);
    --   F birth_date >= death_date (d1jd65): birth_date and death_date, equal dates mean the
    --     unit never exists;
    --   A birth_date after the day analysis starts (d1jd65): birth_date, a birth cannot be
    --     received from the future; the same day is fine;
    --   D death_date > valid_until (d1jd65): death_date and valid_to; death_date = valid_until
    --     ends the row at the death, which is counted in that row.
    v_error_keys_arr TEXT[] := ARRAY['birth_date_raw', 'death_date_raw', 'valid_from_raw', 'valid_to_raw'];
    -- Rule A's today: the day analysis started, in the installation's time zone (the
    -- database's TimeZone setting).
    v_analysis_on DATE;
BEGIN
    RAISE DEBUG '[Job %] analyse_date_consistency (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    v_analysis_on := (COALESCE(v_job.analysis_start_at, now()) AT TIME ZONE current_setting('TimeZone'))::DATE;

    SELECT * INTO v_step
    FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list')
    WHERE code = p_step_code;
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] analyse_date_consistency: step % not found in snapshot', p_job_id, p_step_code;
    END IF;

    -- The rule needs both life dates. A definition whose data table has neither
    -- (a definition without a unit step) has nothing to check: advance only.
    IF EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_job.definition_snapshot->'import_data_column_list') AS idc
        WHERE idc->>'column_name' = 'birth_date_raw' AND idc->>'purpose' = 'source_input'
    ) AND EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_job.definition_snapshot->'import_data_column_list') AS idc
        WHERE idc->>'column_name' = 'death_date_raw' AND idc->>'purpose' = 'source_input'
    ) THEN
        v_sql := format($SQL$
            WITH batch AS (
                SELECT dt.row_id,
                       dt.valid_from,
                       dt.valid_to,
                       dt.valid_until,
                       NULLIF(dt.birth_date_raw, '') AS birth_date_raw,
                       NULLIF(dt.death_date_raw, '') AS death_date_raw
                FROM public.%1$I AS dt
                WHERE dt.batch_seq = $1
                  AND dt.action IS DISTINCT FROM 'skip'
            ),
            distinct_dates AS (
                SELECT birth_date_raw AS date_string FROM batch WHERE birth_date_raw IS NOT NULL
                UNION
                SELECT death_date_raw AS date_string FROM batch WHERE death_date_raw IS NOT NULL
            ),
            -- The same cast the core unit step uses later. An unparseable date is
            -- NULL here; reporting it is the core step's job (a warning), not ours.
            cast_dates AS MATERIALIZED (
                SELECT dd.date_string, sc.p_value
                FROM distinct_dates AS dd
                LEFT JOIN LATERAL import.safe_cast_to_date(dd.date_string, $SQL$ || quote_literal(v_job.date_format) || $SQL$) AS sc ON TRUE
            ),
            checked AS (
                SELECT b.*,
                       bd.p_value AS birth_date,
                       dd.p_value AS death_date,
                       (bd.p_value IS NOT NULL AND b.valid_until IS NOT NULL AND bd.p_value >= b.valid_until) AS born_after_window,
                       -- f2gx3m: a unit valid from a year is born in that year or before it.
                       (bd.p_value IS NOT NULL AND b.valid_from IS NOT NULL AND bd.p_value < b.valid_until
                        AND extract(year FROM b.valid_from) < extract(year FROM bd.p_value)) AS born_in_later_year,
                       (dd.p_value IS NOT NULL AND b.valid_from IS NOT NULL AND dd.p_value <= b.valid_from) AS died_before_window,
                       -- F: the existence window [birth_date, death_date) is empty.
                       (bd.p_value IS NOT NULL AND dd.p_value IS NOT NULL AND dd.p_value <= bd.p_value) AS born_on_or_after_death,
                       -- A: existence cannot start after the day analysis starts.
                       (bd.p_value IS NOT NULL AND %4$L::DATE < bd.p_value) AS born_after_analysis,
                       -- D: the death, the end of existence, is after the row's period.
                       (dd.p_value IS NOT NULL AND b.valid_until IS NOT NULL AND b.valid_until < dd.p_value) AS died_after_window
                FROM batch AS b
                LEFT JOIN cast_dates AS bd ON bd.date_string = b.birth_date_raw
                LEFT JOIN cast_dates AS dd ON dd.date_string = b.death_date_raw
            ),
            described AS (
                SELECT c.*,
                       c.valid_from::TEXT || ' to ' || c.valid_to::TEXT AS period_text
                FROM checked AS c
            ),
            messages AS (
                SELECT d.row_id,
                       (d.born_after_window OR d.born_in_later_year) AS born_after_window,
                       d.died_before_window,
                       (d.born_on_or_after_death OR d.born_after_analysis OR d.died_after_window) AS refused_d1jd65,
                       CASE WHEN d.born_in_later_year AND NOT d.born_after_window THEN
                           'birth_date ' || d.birth_date::TEXT || ' is in a later year than valid_from ' || d.valid_from::TEXT
                           || '. A unit valid from a year is born in that year or before it. Correct birth_date or valid_from.'
                       END AS later_year_message,
                       CASE WHEN d.born_in_later_year AND NOT d.born_after_window THEN
                           'valid_from ' || d.valid_from::TEXT || ' is in an earlier year than birth_date ' || d.birth_date::TEXT
                           || '. A unit valid from a year is born in that year or before it. Correct birth_date or valid_from.'
                       END AS later_year_valid_from_message,
                       CASE WHEN d.born_after_window THEN
                           'birth_date ' || d.birth_date::TEXT || ' is after this row''s period, ' || d.period_text
                           || ', so the unit does not exist in it. Correct birth_date or the period.'
                       END AS birth_message,
                       CASE WHEN d.born_after_window THEN
                           'valid_to ' || d.valid_to::TEXT || ' ends before birth_date ' || d.birth_date::TEXT
                           || ', so the unit does not exist in this row''s period. Correct birth_date or the period.'
                       END AS birth_valid_to_message,
                       CASE WHEN d.died_before_window THEN
                           'death_date ' || d.death_date::TEXT || ' is on or before the start of this row''s period, ' || d.period_text
                           || ', so the unit does not exist in it. Correct death_date or the period.'
                       END AS death_message,
                       CASE WHEN d.died_before_window THEN
                           'valid_from ' || d.valid_from::TEXT || ' is on or after death_date ' || d.death_date::TEXT
                           || ', so the unit does not exist in this row''s period. Correct death_date or the period.'
                       END AS death_valid_from_message,
                       CASE WHEN d.born_on_or_after_death THEN
                           'birth_date ' || d.birth_date::TEXT || ' is on or after death_date ' || d.death_date::TEXT
                           || ', so the unit never exists. Correct birth_date or death_date.'
                       END AS birth_death_message,
                       CASE WHEN d.born_on_or_after_death THEN
                           'death_date ' || d.death_date::TEXT || ' is on or before birth_date ' || d.birth_date::TEXT
                           || ', so the unit never exists. Correct birth_date or death_date.'
                       END AS death_birth_message,
                       CASE WHEN d.born_after_analysis THEN
                           'birth_date ' || d.birth_date::TEXT || ' is after ' || %4$L
                           || ', the day this import was analysed, so the birth has not happened yet. Correct birth_date.'
                       END AS future_birth_message,
                       CASE WHEN d.died_after_window THEN
                           'death_date ' || d.death_date::TEXT || ' is after this row''s period, ' || d.period_text
                           || '. A death belongs in the row whose period ends at it. Correct death_date or the period.'
                       END AS late_death_message,
                       CASE WHEN d.died_after_window THEN
                           'valid_to ' || d.valid_to::TEXT || ' ends before death_date ' || d.death_date::TEXT
                           || '. A death belongs in the row whose period ends at it. Correct death_date or the period.'
                       END AS late_death_valid_to_message
                FROM described AS d
            )
            UPDATE public.%1$I AS dt SET
                state = CASE
                            WHEN m.born_after_window OR m.died_before_window OR m.refused_d1jd65 THEN 'error'::public.import_data_state
                            ELSE dt.state
                        END,
                action = CASE
                            WHEN m.born_after_window OR m.died_before_window OR m.refused_d1jd65 THEN 'skip'::public.import_row_action_type
                            ELSE dt.action
                         END,
                errors = (COALESCE(dt.errors, '{}'::jsonb) - %2$L::TEXT[])
                         || jsonb_strip_nulls(jsonb_build_object(
                                'birth_date_raw', NULLIF(concat_ws(' ', COALESCE(m.birth_message, m.later_year_message), m.birth_death_message, m.future_birth_message), ''),
                                'valid_to_raw',   NULLIF(concat_ws(' ', m.birth_valid_to_message, m.late_death_valid_to_message), ''),
                                'death_date_raw', NULLIF(concat_ws(' ', m.death_message, m.death_birth_message, m.late_death_message), ''),
                                'valid_from_raw', NULLIF(concat_ws(' ', m.death_valid_from_message, m.later_year_valid_from_message), '')
                            )),
                last_completed_priority = %3$L
            FROM messages AS m
            WHERE dt.row_id = m.row_id;
        $SQL$,
            v_data_table_name                                                       /* %1$I */,
            v_error_keys_arr                                                        /* %2$L */,
            v_step.priority                                                         /* %3$L */,
            v_analysis_on                                                           /* %4$L */
        );
        RAISE DEBUG '[Job %] analyse_date_consistency: batch UPDATE SQL: %', p_job_id, v_sql;

        BEGIN
            EXECUTE v_sql USING p_batch_seq;
            GET DIAGNOSTICS v_update_count = ROW_COUNT;
            RAISE DEBUG '[Job %] analyse_date_consistency: checked % rows in batch_seq %', p_job_id, v_update_count, p_batch_seq;
        EXCEPTION WHEN OTHERS THEN
            RAISE WARNING '[Job %] analyse_date_consistency: error during batch update: %', p_job_id, SQLERRM;
            UPDATE public.import_job
            SET error = jsonb_build_object('analyse_date_consistency_batch_error', SQLERRM)::TEXT,
                state = 'failed'
            WHERE id = p_job_id;
            RETURN;
        END;
    ELSE
        RAISE DEBUG '[Job %] analyse_date_consistency: no birth_date_raw/death_date_raw columns; advancing priority only', p_job_id;
    END IF;

    -- Always advance every row of the batch, including rows already skipped by
    -- an earlier step, so the analysis pipeline cannot loop.
    v_sql := format($adv$
        UPDATE public.%1$I AS dt SET last_completed_priority = %2$L
        WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L
    $adv$, v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
    EXECUTE v_sql USING p_batch_seq;

    RAISE DEBUG '[Job %] analyse_date_consistency (Batch): Finished for batch_seq %', p_job_id, p_batch_seq;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_link_establishment_to_legal_unit(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_link_data_cols JSONB;
    v_col_rec RECORD;
    v_sql TEXT;
    v_unpivot_sql TEXT := '';
    v_add_separator BOOLEAN := FALSE;
    v_error_keys_to_clear_arr TEXT[] := ARRAY[]::TEXT[];
    v_fallback_error_key TEXT;
    v_start_time TIMESTAMPTZ;
    v_duration_ms NUMERIC;
    v_total_rows_to_process INT;
BEGIN
    -- Clean up any lingering temp tables from a previous failed run in this session
    IF to_regclass('pg_temp.temp_relevant_rows') IS NOT NULL THEN DROP TABLE temp_relevant_rows; END IF;
    IF to_regclass('pg_temp.temp_precalc') IS NOT NULL THEN DROP TABLE temp_precalc; END IF;
    IF to_regclass('pg_temp.temp_batch_errors') IS NOT NULL THEN DROP TABLE temp_batch_errors; END IF;
    IF to_regclass('pg_temp.temp_lu_coverage') IS NOT NULL THEN DROP TABLE temp_lu_coverage; END IF;
    -- Additional temp tables from optimized approach
    IF to_regclass('pg_temp.temp_unpivoted') IS NOT NULL THEN DROP TABLE temp_unpivoted; END IF;
    IF to_regclass('pg_temp.temp_resolved_distinct') IS NOT NULL THEN DROP TABLE temp_resolved_distinct; END IF;
    IF to_regclass('pg_temp.temp_resolved_idents') IS NOT NULL THEN DROP TABLE temp_resolved_idents; END IF;
    IF to_regclass('pg_temp.temp_row_checks') IS NOT NULL THEN DROP TABLE temp_row_checks; END IF;
    IF to_regclass('pg_temp.temp_errors') IS NOT NULL THEN DROP TABLE temp_errors; END IF;
    IF to_regclass('pg_temp.temp_resolved_links') IS NOT NULL THEN DROP TABLE temp_resolved_links; END IF;
    IF to_regclass('pg_temp.temp_primary_candidates') IS NOT NULL THEN DROP TABLE temp_primary_candidates; END IF;
    IF to_regclass('pg_temp.temp_time_islands') IS NOT NULL THEN DROP TABLE temp_time_islands; END IF;
    IF to_regclass('pg_temp.temp_island_groups') IS NOT NULL THEN DROP TABLE temp_island_groups; END IF;
    IF to_regclass('pg_temp.temp_ranked_primary') IS NOT NULL THEN DROP TABLE temp_ranked_primary; END IF;

    v_start_time := clock_timestamp();
    RAISE DEBUG '[Job %] analyse_link_establishment_to_legal_unit (Optimized): Starting analysis for batch_seq %.', p_job_id, p_batch_seq;

    -- Get job details
    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    v_link_data_cols := v_job.definition_snapshot->'import_data_column_list';

    -- Get step details from snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] % step not found in snapshot', p_job_id, p_step_code; END IF;

    -- Materialize the set of rows to be processed for this step
    CREATE TEMP TABLE temp_relevant_rows (id SERIAL PRIMARY KEY, data_row_id INTEGER NOT NULL) ON COMMIT DROP;
    v_sql := format($$INSERT INTO temp_relevant_rows (data_row_id)
                     SELECT row_id FROM public.%1$I
                     WHERE action IS DISTINCT FROM 'skip' AND last_completed_priority < %2$L$$,
                     v_data_table_name, v_step.priority);
    RAISE DEBUG '[Job %] analyse_link_establishment_to_legal_unit: Materializing relevant rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;
    GET DIAGNOSTICS v_total_rows_to_process = ROW_COUNT;
    IF v_total_rows_to_process = 0 THEN
        RAISE DEBUG '[Job %] No rows with action != ''skip'' found to process for %.', p_job_id, p_step_code;
        -- Even if no rows are actionable, we MUST advance the priority for all rows pending this step to prevent an infinite loop.
        v_sql := format($$
            UPDATE public.%1$I dt SET
                last_completed_priority = %2$L
            WHERE dt.last_completed_priority < %2$L;
        $$, v_data_table_name, v_step.priority);
        RAISE DEBUG '[Job %] analyse_link_establishment_to_legal_unit: Advancing priority for all pending rows to prevent loop. SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        RETURN;
    END IF;
    RAISE DEBUG '[Job %] Found % relevant rows to process for %.', p_job_id, v_total_rows_to_process, p_step_code;
    CREATE INDEX ON temp_relevant_rows (data_row_id);

    -- STEP 1: HOLISTIC PRE-CALCULATION using separate temp tables for performance
    RAISE DEBUG '[Job %] Starting optimized holistic pre-calculation phase.', p_job_id;

    -- Prepare for unpivoting
    SELECT jsonb_agg(value) INTO v_link_data_cols FROM jsonb_array_elements(v_link_data_cols) value
    WHERE (value->>'step_id')::int = v_step.id AND value->>'purpose' = 'source_input';

    IF v_link_data_cols IS NULL OR jsonb_array_length(v_link_data_cols) = 0 THEN
        RAISE DEBUG '[Job %] No legal_unit_* source columns defined for step. Skipping.', p_job_id;
        v_sql := format('UPDATE public.%1$I dt SET last_completed_priority = %2$L FROM temp_relevant_rows tr WHERE dt.row_id = tr.data_row_id', v_data_table_name, v_step.priority);
        RAISE DEBUG '[Job %] analyse_link_establishment_to_legal_unit: Advancing priority for skipped (no link columns) rows with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        RETURN;
    END IF;

    -- Build an efficient unpivot SQL statement using LATERAL VALUES to perform a single scan
    v_unpivot_sql := (
        SELECT string_agg(format('(%L, %I)', col_name, col_name), ', ')
        FROM (
            SELECT value->>'column_name' AS col_name FROM jsonb_array_elements(v_link_data_cols)
        ) q
    );

    SELECT array_agg(value->>'column_name') INTO v_error_keys_to_clear_arr FROM jsonb_array_elements(v_link_data_cols) value;
    v_fallback_error_key := COALESCE(v_error_keys_to_clear_arr[1], 'link_establishment_to_legal_unit_error');

    -- ============================================
    -- OPTIMIZED: Break CTE chain into temp tables
    -- This allows PostgreSQL to optimize each step independently with proper indexes
    -- ============================================

    -- Step 1: Unpivoted - Create and populate temp table
    IF v_unpivot_sql IS NOT NULL AND v_unpivot_sql != '' THEN
        v_sql := format($$
            CREATE TEMP TABLE temp_unpivoted ON COMMIT DROP AS
            SELECT
                dt.row_id as data_row_id,
                v.ident_code,
                v.ident_value
            FROM public.%1$I dt
            JOIN temp_relevant_rows tr ON tr.data_row_id = dt.row_id,
            LATERAL (VALUES %2$s) AS v(ident_code, ident_value)
            WHERE v.ident_value IS NOT NULL AND char_length(trim(v.ident_value)) > 0
        $$, v_data_table_name, v_unpivot_sql);
    ELSE
        v_sql := 'CREATE TEMP TABLE temp_unpivoted (data_row_id INT, ident_code TEXT, ident_value TEXT) ON COMMIT DROP';
    END IF;
    RAISE DEBUG '[Job %] Creating temp_unpivoted', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_unpivoted (data_row_id);
    CREATE INDEX ON temp_unpivoted (ident_code, ident_value);

    -- Step 2: ResolvedDistinctIdents - Resolve unique identifiers to legal units
    v_sql := $$
        CREATE TEMP TABLE temp_resolved_distinct ON COMMIT DROP AS
        SELECT DISTINCT
            substring(up.ident_code from 'legal_unit_(.*)_raw') as ident_type_code,
            up.ident_value,
            xi.legal_unit_id
        FROM temp_unpivoted up
        JOIN public.external_ident_type xit ON xit.code = substring(up.ident_code from 'legal_unit_(.*)_raw')
        LEFT JOIN public.external_ident xi ON xi.type_id = xit.id AND xi.ident = up.ident_value AND xi.legal_unit_id IS NOT NULL
    $$;
    RAISE DEBUG '[Job %] Creating temp_resolved_distinct', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_resolved_distinct (ident_type_code, ident_value);

    -- Step 3: ResolvedIdents - Join back to get resolved LU per row
    v_sql := $$
        CREATE TEMP TABLE temp_resolved_idents ON COMMIT DROP AS
        SELECT
            up.data_row_id,
            up.ident_code,
            up.ident_value,
            rdi.legal_unit_id
        FROM temp_unpivoted up
        LEFT JOIN temp_resolved_distinct rdi ON
            substring(up.ident_code from 'legal_unit_(.*)_raw') = rdi.ident_type_code AND
            up.ident_value = rdi.ident_value
    $$;
    RAISE DEBUG '[Job %] Creating temp_resolved_idents', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_resolved_idents (data_row_id);

    -- Step 4: RowChecks - Aggregate per row with checks
    v_sql := format($$
        CREATE TEMP TABLE temp_row_checks ON COMMIT DROP AS
        SELECT
            tr.data_row_id,
            dt.operation,
            dt.valid_from AS est_valid_from,
            dt.valid_until AS est_valid_until,
            jsonb_build_object(
                'num_idents_provided', COUNT(ri.data_row_id),
                'distinct_lu_ids', COUNT(DISTINCT ri.legal_unit_id),
                'found_lu', MAX(CASE WHEN ri.legal_unit_id IS NOT NULL THEN 1 ELSE 0 END),
                'provided_input_ident_codes', jsonb_agg(DISTINCT ri.ident_code) FILTER (WHERE ri.ident_value IS NOT NULL)
            ) as checks,
            (array_agg(ri.legal_unit_id) FILTER (WHERE ri.legal_unit_id IS NOT NULL))[1] AS resolved_lu_id
        FROM temp_relevant_rows tr
        LEFT JOIN temp_resolved_idents ri ON tr.data_row_id = ri.data_row_id
        JOIN public.%1$I dt ON dt.row_id = tr.data_row_id
        GROUP BY tr.data_row_id, dt.operation, dt.valid_from, dt.valid_until
    $$, v_data_table_name);
    RAISE DEBUG '[Job %] Creating temp_row_checks', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_row_checks (data_row_id);
    CREATE INDEX ON temp_row_checks (resolved_lu_id) WHERE resolved_lu_id IS NOT NULL;

    -- Step 5: LegalUnitCoverage - Pre-calculate range_agg for all involved legal units
    v_sql := $$
        CREATE TEMP TABLE temp_lu_coverage ON COMMIT DROP AS
        SELECT
            lu.id AS legal_unit_id,
            range_agg(lu.valid_range) AS coverage
        FROM public.legal_unit lu
        WHERE lu.id IN (SELECT DISTINCT resolved_lu_id FROM temp_row_checks WHERE resolved_lu_id IS NOT NULL)
        GROUP BY lu.id
    $$;
    RAISE DEBUG '[Job %] Creating temp_lu_coverage', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_lu_coverage (legal_unit_id);

    -- Step 6: Errors - Compute errors per row
    v_sql := format($$
        CREATE TEMP TABLE temp_errors ON COMMIT DROP AS
        SELECT
            rc.data_row_id,
            rc.resolved_lu_id,
            CASE
                WHEN rc.operation != 'update' AND (rc.checks->>'num_idents_provided')::int = 0
                    THEN (SELECT jsonb_object_agg(key, 'Missing legal unit identifier.') FROM unnest(%1$L::TEXT[] || ARRAY[%2$L]) AS key)
                WHEN (rc.checks->>'num_idents_provided')::int > 0 AND (rc.checks->>'found_lu')::int = 0
                    THEN (SELECT jsonb_object_agg(key, 'Legal unit not found with provided identifiers.') FROM jsonb_array_elements_text(COALESCE(rc.checks->'provided_input_ident_codes', '["%2$s"]'::jsonb)) AS key)
                WHEN (rc.checks->>'distinct_lu_ids')::int > 1
                    -- On each identifier, what each legal unit identifier in the row resolves to: its value
                    -- and the legal unit's name and id, its own first (88xdxv).
                    THEN (SELECT jsonb_object_agg(key, (
                              SELECT 'Identifiers point at different legal units: ' || string_agg(
                                  replace(ri.ident_code, '_raw', '') || ' ' || ri.ident_value || ' is legal unit ' ||
                                  COALESCE((SELECT lu.name FROM public.legal_unit AS lu WHERE lu.id = ri.legal_unit_id
                                            ORDER BY lu.valid_from DESC LIMIT 1), '?') ||
                                  ' (id ' || ri.legal_unit_id || ')',
                                  '; ' ORDER BY (ri.ident_code = key) DESC, ri.ident_code)
                              FROM temp_resolved_idents AS ri
                              WHERE ri.data_row_id = rc.data_row_id AND ri.legal_unit_id IS NOT NULL))
                          FROM jsonb_array_elements_text(COALESCE(rc.checks->'provided_input_ident_codes', '["%2$s"]'::jsonb)) AS key)
                WHEN rc.resolved_lu_id IS NOT NULL
                     AND NOT daterange(rc.est_valid_from, rc.est_valid_until, '[)') <@ luc.coverage
                    THEN (SELECT jsonb_object_agg(key, 'Establishment validity [' || rc.est_valid_from || ', ' || COALESCE(rc.est_valid_until::text, 'infinity') || ') not covered by legal unit validity.') FROM jsonb_array_elements_text(COALESCE(rc.checks->'provided_input_ident_codes', '["%2$s"]'::jsonb)) AS key)
                ELSE NULL
            END as errors_jsonb
        FROM temp_row_checks rc
        LEFT JOIN temp_lu_coverage luc ON luc.legal_unit_id = rc.resolved_lu_id
    $$, v_error_keys_to_clear_arr, v_fallback_error_key);
    RAISE DEBUG '[Job %] Creating temp_errors', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_errors (data_row_id);

    -- Step 7: ResolvedLinks - Get resolved links with establishment info. est_exists_from is when the
    -- establishment exists (y0wqg9): its birth date if the definition has one (date_consistency at
    -- priority 12 has refused a birth in a later year than valid_from), else valid_from.
    v_sql := format($$
        CREATE TEMP TABLE temp_resolved_links ON COMMIT DROP AS
        SELECT DISTINCT ON (rc.data_row_id)
            rc.data_row_id,
            rc.resolved_lu_id,
            dt.establishment_id AS current_establishment_id,
            dt.row_id AS original_data_table_row_id,
            dt.valid_from AS est_valid_from,
            dt.valid_until AS est_valid_until,
            public.unit_existence_from(dt.valid_from, %2$s) AS est_exists_from
        FROM temp_row_checks rc
        JOIN public.%1$I dt ON rc.data_row_id = dt.row_id
        WHERE rc.resolved_lu_id IS NOT NULL
    $$, v_data_table_name,
        CASE WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(v_job.definition_snapshot->'import_data_column_list') AS idc
                           WHERE idc->>'column_name' = 'birth_date_raw' AND idc->>'purpose' = 'source_input')
             THEN format($b$(import.safe_cast_to_date(NULLIF(dt.birth_date_raw, ''), %L)).p_value$b$, v_job.date_format)
             ELSE 'NULL::date' END);
    RAISE DEBUG '[Job %] Creating temp_resolved_links', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_resolved_links (data_row_id);
    CREATE INDEX ON temp_resolved_links (resolved_lu_id);

    -- Step 8: PrimaryCandidates - Determine primary candidates
    v_sql := $$
        CREATE TEMP TABLE temp_primary_candidates ON COMMIT DROP AS
        SELECT
            rl.*,
            (NOT EXISTS (
                SELECT 1 FROM public.establishment est
                WHERE est.legal_unit_id = rl.resolved_lu_id AND est.primary_for_legal_unit = TRUE
                  AND est.id IS DISTINCT FROM rl.current_establishment_id
                  AND public.from_until_overlaps(est.valid_from, est.valid_until, rl.est_valid_from, rl.est_valid_until)
            )) AS is_primary_candidate
        FROM temp_resolved_links rl
    $$;
    RAISE DEBUG '[Job %] Creating temp_primary_candidates', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_primary_candidates (data_row_id);

    -- Step 9: TimeIslands - Identify time islands
    v_sql := $$
        CREATE TEMP TABLE temp_time_islands ON COMMIT DROP AS
        SELECT
            *,
            MAX(est_valid_until) OVER (
                PARTITION BY resolved_lu_id
                ORDER BY est_valid_from, est_valid_until, original_data_table_row_id
                ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
            ) as max_prev_until
        FROM temp_primary_candidates
        WHERE is_primary_candidate
    $$;
    RAISE DEBUG '[Job %] Creating temp_time_islands', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_time_islands (data_row_id);

    -- Step 10: IslandGroups - Assign island group IDs
    v_sql := $$
        CREATE TEMP TABLE temp_island_groups ON COMMIT DROP AS
        SELECT
            data_row_id,
            resolved_lu_id,
            SUM(CASE WHEN est_valid_from >= COALESCE(max_prev_until, '-infinity'::date) THEN 1 ELSE 0 END) OVER (
                PARTITION BY resolved_lu_id
                ORDER BY est_valid_from, est_valid_until, original_data_table_row_id
            ) AS island_id
        FROM temp_time_islands
    $$;
    RAISE DEBUG '[Job %] Creating temp_island_groups', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_island_groups (data_row_id);

    -- Step 11: RankedForPrimary - Rank within islands
    v_sql := $$
        CREATE TEMP TABLE temp_ranked_primary ON COMMIT DROP AS
        SELECT
            pc.data_row_id,
            pc.is_primary_candidate,
            ROW_NUMBER() OVER (
                PARTITION BY pc.resolved_lu_id, ig.island_id
                -- The establishment that exists first is primary; the file row only breaks ties (y0wqg9).
                ORDER BY pc.est_exists_from, pc.original_data_table_row_id
            ) as row_num
        FROM temp_primary_candidates pc
        LEFT JOIN temp_island_groups ig ON pc.data_row_id = ig.data_row_id
    $$;
    RAISE DEBUG '[Job %] Creating temp_ranked_primary', p_job_id;
    EXECUTE v_sql;
    CREATE INDEX ON temp_ranked_primary (data_row_id);

    -- Step 12: Final pre-calculation table
    CREATE TEMP TABLE temp_precalc (
        data_row_id INTEGER PRIMARY KEY,
        resolved_lu_id INTEGER,
        primary_for_legal_unit BOOLEAN,
        errors_jsonb JSONB
    ) ON COMMIT DROP;

    v_sql := $$
        INSERT INTO temp_precalc (data_row_id, resolved_lu_id, primary_for_legal_unit, errors_jsonb)
        SELECT
            tr.data_row_id,
            err.resolved_lu_id,
            (rfp.is_primary_candidate AND rfp.row_num = 1) AS primary_for_legal_unit,
            err.errors_jsonb
        FROM temp_relevant_rows tr
        LEFT JOIN temp_errors err ON tr.data_row_id = err.data_row_id
        LEFT JOIN temp_ranked_primary rfp ON tr.data_row_id = rfp.data_row_id
    $$;
    RAISE DEBUG '[Job %] Creating temp_precalc', p_job_id;
    EXECUTE v_sql;

    RAISE DEBUG '[Job %] Optimized holistic pre-calculation phase complete.', p_job_id;

    -- STEP 2: SINGLE HOLISTIC UPDATE
    -- With the pre-calculation done, a single update is safe and efficient.
    RAISE DEBUG '[Job %] Starting single holistic update phase.', p_job_id;
    v_sql := format($$
        UPDATE public.%1$I dt SET
            legal_unit_id = COALESCE(pre.resolved_lu_id, dt.legal_unit_id),  -- Always set if resolved (helps debugging)
            primary_for_legal_unit = CASE
                WHEN pre.errors_jsonb IS NOT NULL THEN dt.primary_for_legal_unit -- Preserve on error
                WHEN pre.resolved_lu_id IS NOT NULL THEN pre.primary_for_legal_unit -- Use new primary status only if LU was resolved
                ELSE dt.primary_for_legal_unit -- Otherwise, preserve existing
            END,
            state = CASE WHEN pre.errors_jsonb IS NOT NULL THEN 'error'::public.import_data_state ELSE dt.state END,
            action = CASE WHEN pre.errors_jsonb IS NOT NULL THEN 'skip'::public.import_row_action_type ELSE dt.action END,
            errors = CASE WHEN pre.errors_jsonb IS NOT NULL THEN dt.errors || pre.errors_jsonb ELSE dt.errors - %2$L::TEXT[] END,
            last_completed_priority = %3$L
        FROM temp_precalc pre
        WHERE dt.row_id = pre.data_row_id
    $$, v_data_table_name, v_error_keys_to_clear_arr, v_step.priority);
    RAISE DEBUG '[Job %] analyse_link_establishment_to_legal_unit: Applying holistic updates with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;
    RAISE DEBUG '[Job %] Holistic update complete.', p_job_id;

    -- Propagate errors to related new entity rows (best-effort)
    BEGIN
        CREATE TEMP TABLE temp_batch_errors (data_row_id INTEGER PRIMARY KEY) ON COMMIT DROP;
        INSERT INTO temp_batch_errors (data_row_id) SELECT data_row_id FROM temp_precalc WHERE errors_jsonb IS NOT NULL;
        CALL import.propagate_fatal_error_to_entity_holistic(p_job_id, v_data_table_name, 'temp_batch_errors', v_error_keys_to_clear_arr, p_step_code);
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_link_establishment_to_legal_unit: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    -- Unconditionally advance priority for all rows that have not yet passed this step to ensure progress.
    v_sql := format($$
        UPDATE public.%1$I dt SET
            last_completed_priority = %2$L
        WHERE dt.last_completed_priority < %2$L;
    $$, v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
    RAISE DEBUG '[Job %] analyse_link_establishment_to_legal_unit (Optimized): Unconditionally advancing priority for all applicable rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;

    v_duration_ms := (EXTRACT(EPOCH FROM (clock_timestamp() - v_start_time)) * 1000);
    RAISE DEBUG '[Job %] analyse_link_establishment_to_legal_unit (Optimized): Finished in % ms.', p_job_id, round(v_duration_ms, 2);
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_legal_unit(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_sql TEXT;
    v_update_count INT := 0;
    v_error_count INT := 0;
    v_data_table_name TEXT;
    v_error_keys_to_clear_arr TEXT[] := ARRAY['name_raw', 'legal_form_code_raw', 'sector_code_raw', 'unit_size_code_raw', 'birth_date_raw', 'death_date_raw', 'status_code_raw', 'legal_unit'];
    v_warning_keys_arr TEXT[] := ARRAY['legal_form_code_raw', 'sector_code_raw', 'unit_size_code_raw', 'birth_date_raw', 'death_date_raw', 'valid_from_raw']; -- Keys that go into warnings
BEGIN
    RAISE DEBUG '[Job %] analyse_legal_unit (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'legal_unit';
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] legal_unit target step not found in snapshot', p_job_id; END IF;

    -- Step 1: Materialize the batch data into a temp table for performance.
    IF to_regclass('pg_temp.t_batch_data') IS NOT NULL THEN DROP TABLE t_batch_data; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_batch_data ON COMMIT DROP AS
        SELECT dt.row_id, dt.operation, dt.name_raw, dt.status_id, dt.legal_unit_id,
               dt.legal_form_code_raw, dt.sector_code_raw, dt.unit_size_code_raw,
               dt.birth_date_raw, dt.death_date_raw, dt.valid_from, dt.valid_until, dt.founding_row_id
        FROM %I dt
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip';
    $$, v_data_table_name);
    EXECUTE v_sql USING p_batch_seq;

    ANALYZE t_batch_data;

    -- Step 2: Resolve all distinct codes and dates from the batch in separate temp tables.
    IF to_regclass('pg_temp.t_resolved_codes') IS NOT NULL THEN DROP TABLE t_resolved_codes; END IF;
    CREATE TEMP TABLE t_resolved_codes ON COMMIT DROP AS
    WITH distinct_codes AS (
        SELECT legal_form_code_raw AS code, 'legal_form' AS type FROM t_batch_data WHERE NULLIF(legal_form_code_raw, '') IS NOT NULL
        UNION SELECT sector_code_raw AS code, 'sector' AS type FROM t_batch_data WHERE NULLIF(sector_code_raw, '') IS NOT NULL
        UNION SELECT unit_size_code_raw AS code, 'unit_size' AS type FROM t_batch_data WHERE NULLIF(unit_size_code_raw, '') IS NOT NULL
    )
    SELECT
        dc.code, dc.type, COALESCE(lf.id, s.id, us.id) AS resolved_id
    FROM distinct_codes dc
    LEFT JOIN public.legal_form_enabled lf ON dc.type = 'legal_form' AND dc.code = lf.code
    LEFT JOIN public.sector_enabled s ON dc.type = 'sector' AND dc.code = s.code
    LEFT JOIN public.unit_size_enabled us ON dc.type = 'unit_size' AND dc.code = us.code;

    IF to_regclass('pg_temp.t_resolved_dates') IS NOT NULL THEN DROP TABLE t_resolved_dates; END IF;
    CREATE TEMP TABLE t_resolved_dates ON COMMIT DROP AS
    WITH distinct_dates AS (
        SELECT birth_date_raw AS date_string FROM t_batch_data WHERE NULLIF(birth_date_raw, '') IS NOT NULL
        UNION SELECT death_date_raw AS date_string FROM t_batch_data WHERE NULLIF(death_date_raw, '') IS NOT NULL
    )
    SELECT dd.date_string, sc.p_value, sc.p_error_message
    FROM distinct_dates dd
    LEFT JOIN LATERAL import.safe_cast_to_date(dd.date_string, v_job.date_format) AS sc ON TRUE;

    ANALYZE t_resolved_codes;
    ANALYZE t_resolved_dates;

    -- Rows that start their unit's timeline (STATBUS-580): no other row of the same unit in this file
    -- (founding_row_id, all batches) and no stored version of the unit starts earlier. Only such a row can
    -- move its valid_from back to the birth date; later pieces start after an earlier piece by design.
    IF to_regclass('pg_temp.t_timeline_start') IS NOT NULL THEN DROP TABLE t_timeline_start; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_timeline_start ON COMMIT DROP AS
        SELECT bd.row_id
        FROM t_batch_data AS bd
        WHERE NOT EXISTS (SELECT 1 FROM public.%1$I AS other
                           WHERE other.founding_row_id = bd.founding_row_id
                             AND other.valid_from < bd.valid_from
                             AND other.action IS DISTINCT FROM 'skip')
          AND NOT EXISTS (SELECT 1 FROM public.legal_unit AS stored
                           WHERE stored.id = bd.legal_unit_id
                             AND stored.valid_from < bd.valid_from);
    $$, v_data_table_name /* %1$I */);
    EXECUTE v_sql;

    -- 2tsdqp: when each existing legal unit in the batch first exists. A row that starts before it
    -- asks the merge (insert_or_update = MERGE_ENTITY_PATCH) to create that earlier stretch from the
    -- file's columns alone, so the row must carry what a new version needs: a name.
    -- 2tsdqp: t_unit_first was this table's name in migration 20261128165630.
    IF to_regclass('pg_temp.t_unit_first') IS NOT NULL THEN DROP TABLE t_unit_first; END IF;
    IF to_regclass('pg_temp.t_unit_life') IS NOT NULL THEN DROP TABLE t_unit_life; END IF;
    -- 2tsdqp: the stretches each existing legal unit in the batch has a stored version for. Where a row
    -- reaches outside them (before the first, in a gap, after the last), the merge creates the unit there
    -- from the file's columns alone, so the row must carry a name.
    CREATE TEMP TABLE t_unit_life ON COMMIT DROP AS
    SELECT stored.id AS legal_unit_id,
           min(stored.valid_from) AS first_valid_from,
           range_agg(daterange(stored.valid_from, stored.valid_until)) AS life
    FROM public.legal_unit AS stored
    WHERE stored.id IN (SELECT bd.legal_unit_id FROM t_batch_data AS bd WHERE bd.legal_unit_id IS NOT NULL)
    GROUP BY stored.id;

    -- Step 3: Perform the main update using the pre-resolved lookup tables.
    v_sql := format($SQL$
        WITH lookups_base AS (
            SELECT
                bd.row_id as data_row_id, bd.valid_from, bd.valid_until,
                bd.operation, bd.name_raw as name, bd.status_id, bd.legal_unit_id,
                bd.legal_form_code_raw as legal_form_code,
                bd.sector_code_raw as sector_code,
                bd.unit_size_code_raw as unit_size_code,
                bd.birth_date_raw as birth_date,
                bd.death_date_raw as death_date,
                lf.resolved_id as resolved_legal_form_id,
                s.resolved_id as resolved_sector_id,
                us.resolved_id as resolved_unit_size_id,
                b_date.p_value as resolved_typed_birth_date,
                b_date.p_error_message as birth_date_error_msg,
                d_date.p_value as resolved_typed_death_date,
                d_date.p_error_message as death_date_error_msg
            FROM t_batch_data bd
            LEFT JOIN t_resolved_codes lf ON bd.legal_form_code_raw = lf.code AND lf.type = 'legal_form'
            LEFT JOIN t_resolved_codes s ON bd.sector_code_raw = s.code AND s.type = 'sector'
            LEFT JOIN t_resolved_codes us ON bd.unit_size_code_raw = us.code AND us.type = 'unit_size'
            LEFT JOIN t_resolved_dates b_date ON bd.birth_date_raw = b_date.date_string
            LEFT JOIN t_resolved_dates d_date ON bd.death_date_raw = d_date.date_string
        ), lookups AS (
            SELECT lb.*,
                   -- STATBUS-580: born earlier in the same year as the period this row starts the unit's timeline
                   -- with, so history counts the unit as added in that month, not as born.
                   (ts.row_id IS NOT NULL
                    AND lb.resolved_typed_birth_date < lb.valid_from
                    AND date_trunc('year', lb.resolved_typed_birth_date) = date_trunc('year', lb.valid_from)) AS born_before_timeline,
                   -- 2tsdqp: the first date of an existing unit this nameless row would create earlier.
                   CASE WHEN uf.first_valid_from > lb.valid_from AND NULLIF(trim(lb.name), '') IS NULL
                        THEN uf.first_valid_from END AS needs_name_before,
                   -- 2tsdqp: the first stretch from the unit's first date on that this nameless row reaches
                   -- and the unit has no version for (a gap, or after its last version).
                   CASE WHEN uf.first_valid_from <= lb.valid_from AND NULLIF(trim(lb.name), '') IS NULL
                        THEN (SELECT r FROM unnest(datemultirange(daterange(lb.valid_from, lb.valid_until)) - uf.life) AS r
                              ORDER BY lower(r) LIMIT 1) END AS needs_name_in
            FROM lookups_base AS lb
            LEFT JOIN t_timeline_start AS ts ON ts.row_id = lb.data_row_id
            LEFT JOIN t_unit_life AS uf ON uf.legal_unit_id = lb.legal_unit_id
        )
        UPDATE public.%1$I dt SET
            name = NULLIF(trim(l.name), ''),
            legal_form_id = l.resolved_legal_form_id,
            sector_id = l.resolved_sector_id,
            unit_size_id = l.resolved_unit_size_id,
            birth_date = l.resolved_typed_birth_date,
            death_date = l.resolved_typed_death_date,
            state = CASE
                        WHEN l.legal_unit_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'error'::public.import_data_state
                        WHEN %4$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN 'error'::public.import_data_state
                        WHEN l.needs_name_before IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.needs_name_in IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.legal_unit_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN 'error'::public.import_data_state
                        WHEN ('legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL) OR ('sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN 'error'::public.import_data_state
                        ELSE 'analysing'::public.import_data_state
                    END,
            action = CASE
                        WHEN l.legal_unit_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN %4$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.needs_name_before IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.needs_name_in IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.legal_unit_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN ('legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL) OR ('sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN 'skip'::public.import_row_action_type
                        ELSE dt.action
                     END,
            errors = CASE
                        WHEN l.legal_unit_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw', 'Missing required name for legal unit.')
                        WHEN %4$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw',
                                'The name is empty. In this job an empty cell clears the stored value ("Empty clears"), and a legal unit'
                                || ' cannot be without a name. Give the name, or import with "Empty keeps".')
                        WHEN l.needs_name_before IS NOT NULL THEN
                            dt.errors || jsonb_build_object('name_raw',
                                'This legal unit exists from ' || l.needs_name_before || '. A row starting ' || l.valid_from
                                || ' would create it earlier and needs a name. Start the row on ' || l.needs_name_before
                                || ' or later, or give the name.')
                        WHEN l.needs_name_in IS NOT NULL THEN
                            dt.errors || jsonb_build_object('name_raw',
                                'This legal unit has no version from ' || lower(l.needs_name_in)
                                || CASE WHEN upper_inf(l.needs_name_in) OR upper(l.needs_name_in) = 'infinity'::date THEN ' on'
                                        ELSE ' to ' || (upper(l.needs_name_in) - 1) END
                                || '. A row reaching it would create the unit there and needs a name. Give the name,'
                                || ' or keep the row within the unit''s existing versions.')
                        WHEN l.legal_unit_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN
                            dt.errors || jsonb_build_object('status_code_raw',
                                'A new unit needs a status, and no status is marked as the default. Give the status in the file, or mark a status as the default.')
                        WHEN ('legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL) OR ('sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN
                            (dt.errors - %2$L::TEXT[]) || jsonb_strip_nulls(jsonb_build_object('legal_form_code_raw', CASE WHEN 'legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL THEN 'The legal form ''' || l.legal_form_code || ''' is not a legal form in use. Fix the code, or leave the cell empty to clear the stored legal form (this job clears what a cell leaves empty, "Empty clears").' END) || jsonb_build_object('sector_code_raw', CASE WHEN 'sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN 'The sector ''' || l.sector_code || ''' is not a sector in use. Fix the code, or leave the cell empty to clear the stored sector (this job clears what a cell leaves empty, "Empty clears").' END) || jsonb_build_object('unit_size_code_raw', CASE WHEN 'unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN 'The unit size ''' || l.unit_size_code || ''' is not a unit size in use. Fix the code, or leave the cell empty to clear the stored unit size (this job clears what a cell leaves empty, "Empty clears").' END))
                        ELSE
                            dt.errors - %2$L::TEXT[]
                    END,
            warnings = CASE
                                WHEN l.operation = 'update' OR NULLIF(trim(l.name), '') IS NOT NULL THEN
                                    jsonb_strip_nulls(
                                     (dt.warnings - %3$L::TEXT[]) ||
                                     jsonb_build_object('legal_form_code_raw', CASE WHEN NOT 'legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL THEN l.legal_form_code ELSE NULL END) ||
                                     jsonb_build_object('sector_code_raw', CASE WHEN NOT 'sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN l.sector_code ELSE NULL END) ||
                                     jsonb_build_object('unit_size_code_raw', CASE WHEN NOT 'unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN l.unit_size_code ELSE NULL END) ||
                                     jsonb_build_object('birth_date_raw', CASE
                                         WHEN NULLIF(l.birth_date, '') IS NOT NULL AND l.birth_date_error_msg IS NOT NULL THEN l.birth_date
                                         ELSE NULL END) ||
                                     -- STATBUS-580: the birth date is the fact; valid_from is the field to correct.
                                     jsonb_build_object('valid_from_raw', CASE
                                         WHEN l.born_before_timeline THEN
                                             'After the birth date ' || l.resolved_typed_birth_date || ' in the same year. If the unit existed from birth, set valid_from to '
                                             || l.resolved_typed_birth_date || '. Why: history counts the unit as added in ' || to_char(l.valid_from, 'FMMonth YYYY')
                                             || ', not as born, so it is missing from the births of ' || to_char(l.valid_from, 'YYYY') || '.'
                                         ELSE NULL END) ||
                                     jsonb_build_object('death_date_raw', CASE WHEN NULLIF(l.death_date, '') IS NOT NULL AND l.death_date_error_msg IS NOT NULL THEN l.death_date ELSE NULL END)
                                    )
                                ELSE dt.warnings
                            END
        FROM lookups l
        WHERE dt.row_id = l.data_row_id;
    $SQL$,
        v_data_table_name,             -- %1$I
        v_error_keys_to_clear_arr,     -- %2$L
        v_warning_keys_arr,           -- %3$L
        -- dbmsxy: under Empty clears an empty name cell would empty the stored name, which a unit needs.
        v_job.empty_cells = 'upsert' AND EXISTS (
            SELECT 1 FROM public.import_job_column AS jc
             WHERE jc.job_id = v_job.id AND jc.use = 'used' AND jc.data_column = 'name_raw'),  -- %4$L
        -- The columns this job clears (Empty clears): an unknown code in one of them refuses the row.
        import.columns_whose_empty_cell_clears(v_job)  -- %5$L
    );

    BEGIN
        RAISE DEBUG '[Job %] analyse_legal_unit: Updating batch data with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_legal_unit: Updated % rows in batch.', p_job_id, v_update_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_legal_unit: Error during batch update: %', p_job_id, SQLERRM;
        UPDATE public.import_job SET error = jsonb_build_object('analyse_legal_unit_batch_error', SQLERRM)::TEXT, state = 'failed' WHERE id = p_job_id;
        -- Don't re-raise - job is marked as failed
    END;

    -- Unconditionally advance priority for all rows in batch to ensure progress
    v_sql := format('UPDATE public.%1$I dt SET last_completed_priority = %2$L WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L',
                    v_data_table_name, v_step.priority);
    RAISE DEBUG '[Job %] analyse_legal_unit: Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;

    BEGIN
        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name, v_error_keys_to_clear_arr);
        RAISE DEBUG '[Job %] analyse_legal_unit: Counting errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_legal_unit: Estimated errors in this step for batch: %', p_job_id, v_error_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_legal_unit: Error during error count: %', p_job_id, SQLERRM;
    END;

    -- Propagate errors to all rows of a new entity if one fails (best-effort)
    BEGIN
        CALL import.propagate_fatal_error_to_entity_batch(p_job_id, v_data_table_name, p_batch_seq, v_error_keys_to_clear_arr, 'analyse_legal_unit');
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_legal_unit: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    -- Resolve primary_for_enterprise conflicts (best-effort)
    BEGIN
        RAISE DEBUG '[Job %] analyse_legal_unit: Resolving primary_for_enterprise conflicts within the batch in %s.', p_job_id, v_data_table_name;
        v_sql := format($$
            WITH BatchPrimaries AS (
                SELECT
                    src.row_id,
                    FIRST_VALUE(src.row_id) OVER (
                        PARTITION BY src.enterprise_id, daterange(src.valid_from, src.valid_until, '[)')
                        ORDER BY src.legal_unit_id ASC NULLS LAST, src.row_id ASC
                    ) as winner_row_id
                FROM public.%1$I src
                WHERE src.batch_seq = $1
                  AND src.primary_for_enterprise = true
                  AND src.enterprise_id IS NOT NULL
            )
            UPDATE public.%1$I dt
            SET primary_for_enterprise = false
            FROM BatchPrimaries bp
            WHERE dt.row_id = bp.row_id
              AND dt.row_id != bp.winner_row_id
              AND dt.primary_for_enterprise = true;
        $$, v_data_table_name);
        RAISE DEBUG '[Job %] analyse_legal_unit: Resolving primary conflicts with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_legal_unit: Non-fatal error during primary conflict resolution: %', p_job_id, SQLERRM;
    END;

    RAISE DEBUG '[Job %] analyse_legal_unit (Batch): Finished analysis for batch.', p_job_id;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_establishment(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    v_sql TEXT;
    v_error_keys_to_clear_arr TEXT[] := ARRAY['name_raw', 'sector_code_raw', 'unit_size_code_raw', 'birth_date_raw', 'death_date_raw', 'status_code_raw', 'establishment'];
    v_warning_keys_arr TEXT[] := ARRAY['sector_code_raw', 'unit_size_code_raw', 'birth_date_raw', 'death_date_raw', 'valid_from_raw'];
BEGIN
    RAISE DEBUG '[Job %] analyse_establishment (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'establishment';
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] establishment target not found in snapshot', p_job_id; END IF;

    -- Step 1: Materialize the batch data into a temp table for performance.
    -- 2tsdqp: parent_id is the row's link to its parent, which a new version of the establishment
    -- needs: its legal unit (establishment_formal) or its enterprise (establishment_informal).
    IF to_regclass('pg_temp.t_batch_data') IS NOT NULL THEN DROP TABLE t_batch_data; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_batch_data ON COMMIT DROP AS
        SELECT dt.row_id, dt.operation, dt.name_raw, dt.status_id, establishment_id,
               dt.sector_code_raw, dt.unit_size_code_raw, dt.birth_date_raw, dt.death_date_raw,
               dt.valid_from, dt.valid_until, dt.founding_row_id, dt.%2$I AS parent_id
        FROM %1$I dt
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip';
    $$, v_data_table_name,
        CASE WHEN v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_informal'
             THEN 'enterprise_id' ELSE 'legal_unit_id' END);
    EXECUTE v_sql USING p_batch_seq;

    ANALYZE t_batch_data;

    -- Step 2: Resolve all distinct codes and dates from the batch in separate temp tables.
    IF to_regclass('pg_temp.t_resolved_codes') IS NOT NULL THEN DROP TABLE t_resolved_codes; END IF;
    CREATE TEMP TABLE t_resolved_codes ON COMMIT DROP AS
    WITH distinct_codes AS (
        SELECT sector_code_raw AS code, 'sector' AS type FROM t_batch_data WHERE NULLIF(sector_code_raw, '') IS NOT NULL
        UNION SELECT unit_size_code_raw AS code, 'unit_size' AS type FROM t_batch_data WHERE NULLIF(unit_size_code_raw, '') IS NOT NULL
    )
    SELECT
        dc.code, dc.type, COALESCE(s.id, us.id) AS resolved_id
    FROM distinct_codes dc
    LEFT JOIN public.sector_enabled s ON dc.type = 'sector' AND dc.code = s.code
    LEFT JOIN public.unit_size_enabled us ON dc.type = 'unit_size' AND dc.code = us.code;

    IF to_regclass('pg_temp.t_resolved_dates') IS NOT NULL THEN DROP TABLE t_resolved_dates; END IF;
    CREATE TEMP TABLE t_resolved_dates ON COMMIT DROP AS
    WITH distinct_dates AS (
        SELECT birth_date_raw AS date_string FROM t_batch_data WHERE NULLIF(birth_date_raw, '') IS NOT NULL
        UNION SELECT death_date_raw AS date_string FROM t_batch_data WHERE NULLIF(death_date_raw, '') IS NOT NULL
    )
    SELECT dd.date_string, sc.p_value, sc.p_error_message
    FROM distinct_dates dd
    LEFT JOIN LATERAL import.safe_cast_to_date(dd.date_string, v_job.date_format) AS sc ON TRUE;

    ANALYZE t_resolved_codes;
    ANALYZE t_resolved_dates;

    -- Rows that start their unit's timeline (STATBUS-580): no other row of the same unit in this file
    -- (founding_row_id, all batches) and no stored version of the unit starts earlier. Only such a row can
    -- move its valid_from back to the birth date; later pieces start after an earlier piece by design.
    IF to_regclass('pg_temp.t_timeline_start') IS NOT NULL THEN DROP TABLE t_timeline_start; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_timeline_start ON COMMIT DROP AS
        SELECT bd.row_id
        FROM t_batch_data AS bd
        WHERE NOT EXISTS (SELECT 1 FROM public.%1$I AS other
                           WHERE other.founding_row_id = bd.founding_row_id
                             AND other.valid_from < bd.valid_from
                             AND other.action IS DISTINCT FROM 'skip')
          AND NOT EXISTS (SELECT 1 FROM public.establishment AS stored
                           WHERE stored.id = bd.establishment_id
                             AND stored.valid_from < bd.valid_from);
    $$, v_data_table_name /* %1$I */);
    EXECUTE v_sql;

    -- 2tsdqp: when each existing establishment in the batch first exists. A row that starts before it
    -- asks the merge (insert_or_update = MERGE_ENTITY_PATCH) to create that earlier stretch from the
    -- file's columns alone, so the row must carry what a new version needs: a name and its parent.
    -- 2tsdqp: t_unit_first was this table's name in migration 20261128165630.
    IF to_regclass('pg_temp.t_unit_first') IS NOT NULL THEN DROP TABLE t_unit_first; END IF;
    IF to_regclass('pg_temp.t_unit_life') IS NOT NULL THEN DROP TABLE t_unit_life; END IF;
    -- 2tsdqp: the stretches each existing establishment in the batch has a stored version for. Where a
    -- row reaches outside them (before the first, in a gap, after the last), the merge creates it there
    -- from the file's columns alone, so the row must carry a name and its parent.
    CREATE TEMP TABLE t_unit_life ON COMMIT DROP AS
    SELECT stored.id AS establishment_id,
           min(stored.valid_from) AS first_valid_from,
           range_agg(daterange(stored.valid_from, stored.valid_until)) AS life
    FROM public.establishment AS stored
    WHERE stored.id IN (SELECT bd.establishment_id FROM t_batch_data AS bd WHERE bd.establishment_id IS NOT NULL)
    GROUP BY stored.id;

    -- Step 3: Perform the main update using the pre-resolved lookup tables.
    v_sql := format($SQL$
        WITH lookups_base AS (
            SELECT
                bd.row_id as data_row_id, bd.valid_from, bd.valid_until,
                bd.operation, bd.name_raw as name, bd.status_id, bd.establishment_id, bd.parent_id,
                bd.sector_code_raw as sector_code, bd.unit_size_code_raw as unit_size_code,
                bd.birth_date_raw as birth_date, bd.death_date_raw as death_date,
                s.resolved_id as resolved_sector_id,
                us.resolved_id as resolved_unit_size_id,
                b_date.p_value as resolved_typed_birth_date,
                b_date.p_error_message as birth_date_error_msg,
                d_date.p_value as resolved_typed_death_date,
                d_date.p_error_message as death_date_error_msg
            FROM t_batch_data bd
            LEFT JOIN t_resolved_codes s ON bd.sector_code_raw = s.code AND s.type = 'sector'
            LEFT JOIN t_resolved_codes us ON bd.unit_size_code_raw = us.code AND us.type = 'unit_size'
            LEFT JOIN t_resolved_dates b_date ON bd.birth_date_raw = b_date.date_string
            LEFT JOIN t_resolved_dates d_date ON bd.death_date_raw = d_date.date_string
        ), lookups AS (
            SELECT lb.*,
                   -- STATBUS-580: born earlier in the same year as the period this row starts the unit's timeline
                   -- with, so history counts the unit as added in that month, not as born.
                   (ts.row_id IS NOT NULL
                    AND lb.resolved_typed_birth_date < lb.valid_from
                    AND date_trunc('year', lb.resolved_typed_birth_date) = date_trunc('year', lb.valid_from)) AS born_before_timeline,
                   -- 2tsdqp: the first date of an existing establishment this row would create earlier
                   -- without what a new version needs.
                   CASE WHEN uf.first_valid_from > lb.valid_from
                             AND (NULLIF(trim(lb.name), '') IS NULL OR lb.parent_id IS NULL)
                        THEN uf.first_valid_from END AS incomplete_before,
                   -- 2tsdqp: the first stretch from the establishment's first date on that this row reaches
                   -- without what a new version needs, and the establishment has no version for.
                   CASE WHEN uf.first_valid_from <= lb.valid_from
                             AND (NULLIF(trim(lb.name), '') IS NULL OR lb.parent_id IS NULL)
                        THEN (SELECT r FROM unnest(datemultirange(daterange(lb.valid_from, lb.valid_until)) - uf.life) AS r
                              ORDER BY lower(r) LIMIT 1) END AS incomplete_in
            FROM lookups_base AS lb
            LEFT JOIN t_timeline_start AS ts ON ts.row_id = lb.data_row_id
            LEFT JOIN t_unit_life AS uf ON uf.establishment_id = lb.establishment_id
        )
        UPDATE public.%1$I dt SET
            name = NULLIF(trim(l.name), ''),
            sector_id = CASE WHEN %5$L::boolean THEN NULL ELSE l.resolved_sector_id END,
            unit_size_id = l.resolved_unit_size_id,
            birth_date = l.resolved_typed_birth_date,
            death_date = l.resolved_typed_death_date,
            state = CASE
                        WHEN l.establishment_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'error'::public.import_data_state
                        WHEN %6$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN 'error'::public.import_data_state
                        WHEN l.incomplete_before IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.incomplete_in IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.establishment_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN 'error'::public.import_data_state
                        WHEN ('sector_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN 'error'::public.import_data_state
                        ELSE 'analysing'::public.import_data_state
                    END,
            action = CASE
                        WHEN l.establishment_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN %6$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.incomplete_before IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.incomplete_in IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.establishment_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN ('sector_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN 'skip'::public.import_row_action_type
                        ELSE dt.action
                     END,
            errors = CASE
                        WHEN l.establishment_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw', 'Missing required name')
                        WHEN %6$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw',
                                'The name is empty. In this job an empty cell clears the stored value ("Empty clears"), and an establishment'
                                || ' cannot be without a name. Give the name, or import with "Empty keeps".')
                        WHEN l.incomplete_before IS NOT NULL THEN
                            dt.errors || jsonb_build_object('establishment',
                                'This establishment exists from ' || l.incomplete_before || '. A row starting ' || l.valid_from
                                || ' would create it earlier and needs '
                                || concat_ws(' and ',
                                       CASE WHEN NULLIF(trim(l.name), '') IS NULL THEN 'a name' END,
                                       CASE WHEN l.parent_id IS NULL THEN %4$L END)
                                || '. Start the row on ' || l.incomplete_before || ' or later, or give them.')
                        WHEN l.incomplete_in IS NOT NULL THEN
                            dt.errors || jsonb_build_object('establishment',
                                'This establishment has no version from ' || lower(l.incomplete_in)
                                || CASE WHEN upper_inf(l.incomplete_in) OR upper(l.incomplete_in) = 'infinity'::date THEN ' on'
                                        ELSE ' to ' || (upper(l.incomplete_in) - 1) END
                                || '. A row reaching it would create the establishment there and needs '
                                || concat_ws(' and ',
                                       CASE WHEN NULLIF(trim(l.name), '') IS NULL THEN 'a name' END,
                                       CASE WHEN l.parent_id IS NULL THEN %4$L END)
                                || '. Give them, or keep the row within its existing versions.')
                        -- 2tsdqp: an establishment of a legal unit takes its sector from its legal unit
                        -- (constraint 'enterprise_id enables sector_id'); one directly under an
                        -- enterprise keeps its own.
                        WHEN %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL THEN
                            dt.errors || jsonb_build_object('sector_code_raw',
                                'An establishment of a legal unit has the sector of its legal unit, so it cannot have its own ('
                                || l.sector_code || '). Leave the sector out, or set it on the legal unit.')
                        WHEN l.establishment_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN
                            dt.errors || jsonb_build_object('status_code_raw',
                                'A new unit needs a status, and no status is marked as the default. Give the status in the file, or mark a status as the default.')
                        WHEN ('sector_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN
                            (dt.errors - %2$L::TEXT[]) || jsonb_strip_nulls(jsonb_build_object('sector_code_raw', CASE WHEN 'sector_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN 'The sector ''' || l.sector_code || ''' is not a sector in use. Fix the code, or leave the cell empty to clear the stored sector (this job clears what a cell leaves empty, "Empty clears").' END) || jsonb_build_object('unit_size_code_raw', CASE WHEN 'unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN 'The unit size ''' || l.unit_size_code || ''' is not a unit size in use. Fix the code, or leave the cell empty to clear the stored unit size (this job clears what a cell leaves empty, "Empty clears").' END))
                        ELSE
                            dt.errors - %2$L::TEXT[]
                    END,
            warnings = CASE
                                WHEN l.operation = 'update' OR NULLIF(trim(l.name), '') IS NOT NULL THEN
                                    jsonb_strip_nulls(
                                     (dt.warnings - %3$L::TEXT[]) ||
                                     jsonb_build_object('sector_code_raw', CASE WHEN NOT 'sector_code_raw' = ANY (%7$L::text[]) AND NOT %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN l.sector_code ELSE NULL END) ||
                                     jsonb_build_object('unit_size_code_raw', CASE WHEN NOT 'unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN l.unit_size_code ELSE NULL END) ||
                                     jsonb_build_object('birth_date_raw', CASE
                                         WHEN NULLIF(l.birth_date, '') IS NOT NULL AND l.birth_date_error_msg IS NOT NULL THEN l.birth_date
                                         ELSE NULL END) ||
                                     -- STATBUS-580: the birth date is the fact; valid_from is the field to correct.
                                     jsonb_build_object('valid_from_raw', CASE
                                         WHEN l.born_before_timeline THEN
                                             'After the birth date ' || l.resolved_typed_birth_date || ' in the same year. If the unit existed from birth, set valid_from to '
                                             || l.resolved_typed_birth_date || '. Why: history counts the unit as added in ' || to_char(l.valid_from, 'FMMonth YYYY')
                                             || ', not as born, so it is missing from the births of ' || to_char(l.valid_from, 'YYYY') || '.'
                                         ELSE NULL END) ||
                                     jsonb_build_object('death_date_raw', CASE WHEN NULLIF(l.death_date, '') IS NOT NULL AND l.death_date_error_msg IS NOT NULL THEN l.death_date ELSE NULL END)
                                    )
                                ELSE dt.warnings
                            END
        FROM lookups l
        WHERE dt.row_id = l.data_row_id;
    $SQL$,
        v_data_table_name,            -- %1$I
        v_error_keys_to_clear_arr,    -- %2$L
        v_warning_keys_arr,           -- %3$L
        CASE WHEN v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_informal'
             THEN 'its enterprise' ELSE 'its legal unit' END,  -- %4$L
        v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_formal',  -- %5$L: the sector is its legal unit's
        -- dbmsxy: under Empty clears an empty name cell would empty the stored name, which a unit needs.
        v_job.empty_cells = 'upsert' AND EXISTS (
            SELECT 1 FROM public.import_job_column AS jc
             WHERE jc.job_id = v_job.id AND jc.use = 'used' AND jc.data_column = 'name_raw'),  -- %6$L
        -- The columns this job clears (Empty clears): an unknown code in one of them refuses the row.
        import.columns_whose_empty_cell_clears(v_job)  -- %7$L
    );

    BEGIN
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_establishment: Updated % rows in batch.', p_job_id, v_update_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_establishment: Error during batch update: %', p_job_id, SQLERRM;
        UPDATE public.import_job SET error = jsonb_build_object('analyse_establishment_batch_error', SQLERRM)::TEXT, state = 'failed' WHERE id = p_job_id;
        -- Don't re-raise - job is marked as failed
    END;

    -- Unconditionally advance priority for all rows in batch to ensure progress
    v_sql := format('UPDATE public.%1$I dt SET last_completed_priority = %2$L WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L',
                    v_data_table_name, v_step.priority);
    RAISE DEBUG '[Job %] analyse_establishment: Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;

    BEGIN
        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name, v_error_keys_to_clear_arr);
        RAISE DEBUG '[Job %] analyse_establishment: Counting errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_establishment: Estimated errors in this step for batch: %', p_job_id, v_error_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_establishment: Error during error count: %', p_job_id, SQLERRM;
    END;

    -- Propagate errors to all rows of a new entity if one fails (best-effort)
    BEGIN
        CALL import.propagate_fatal_error_to_entity_batch(p_job_id, v_data_table_name, p_batch_seq, v_error_keys_to_clear_arr, 'analyse_establishment');
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_establishment: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    -- Resolve primary conflicts (best-effort)
    BEGIN
        IF v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_formal' THEN
            v_sql := format($$
                WITH BatchPrimaries AS (
                    SELECT src.row_id, FIRST_VALUE(src.row_id) OVER (PARTITION BY src.legal_unit_id, daterange(src.valid_from, src.valid_until, '[)') ORDER BY src.establishment_id ASC NULLS LAST, src.row_id ASC) as winner_row_id
                    FROM public.%1$I src WHERE src.batch_seq = $1 AND src.primary_for_legal_unit = true AND src.legal_unit_id IS NOT NULL
                )
                UPDATE public.%1$I dt SET primary_for_legal_unit = false FROM BatchPrimaries bp
                WHERE dt.row_id = bp.row_id AND dt.row_id != bp.winner_row_id AND dt.primary_for_legal_unit = true;
            $$, v_data_table_name);
            RAISE DEBUG '[Job %] analyse_establishment: Resolving primary conflicts (formal) with SQL: %', p_job_id, v_sql;
            EXECUTE v_sql USING p_batch_seq;
        ELSIF v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_informal' THEN
            v_sql := format($$
                WITH BatchPrimaries AS (
                    SELECT src.row_id, FIRST_VALUE(src.row_id) OVER (PARTITION BY src.enterprise_id, daterange(src.valid_from, src.valid_until, '[)') ORDER BY src.establishment_id ASC NULLS LAST, src.row_id ASC) as winner_row_id
                    FROM public.%1$I src WHERE src.batch_seq = $1 AND src.primary_for_enterprise = true AND src.enterprise_id IS NOT NULL
                )
                UPDATE public.%1$I dt SET primary_for_enterprise = false FROM BatchPrimaries bp
                WHERE dt.row_id = bp.row_id AND dt.row_id != bp.winner_row_id AND dt.primary_for_enterprise = true;
            $$, v_data_table_name);
            RAISE DEBUG '[Job %] analyse_establishment: Resolving primary conflicts (informal) with SQL: %', p_job_id, v_sql;
            EXECUTE v_sql USING p_batch_seq;
        END IF;
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_establishment: Non-fatal error during primary conflict resolution: %', p_job_id, SQLERRM;
    END;

    RAISE DEBUG '[Job %] analyse_establishment (Batch): Finished analysis for batch. Total errors in batch: %', p_job_id, v_error_count;
END;
$procedure$
;

-- The birth and death dates go back to the legal_unit and establishment steps.
INSERT INTO public.import_data_column (step_id, priority, column_name, column_type, purpose, is_nullable, default_value,
                                       is_uniquely_identifying, created_at, updated_at, target_pg_type, file_requires)
SELECT (SELECT id FROM public.import_step WHERE code = 'establishment'),
       CASE dc.column_name WHEN 'birth_date_raw' THEN 3 WHEN 'death_date_raw' THEN 4 WHEN 'birth_date' THEN 11 WHEN 'death_date' THEN 12 END,
       dc.column_name, dc.column_type, dc.purpose, dc.is_nullable, dc.default_value,
       dc.is_uniquely_identifying, dc.created_at, dc.updated_at, dc.target_pg_type, dc.file_requires
  FROM public.import_data_column AS dc
 WHERE dc.step_id = (SELECT id FROM public.import_step WHERE code = 'date_consistency')
 ORDER BY dc.priority;

UPDATE public.import_mapping AS m
   SET target_data_column_id = est_dc.id
  FROM public.import_data_column AS moved, public.import_data_column AS est_dc, public.import_definition_step AS ds
 WHERE m.target_data_column_id = moved.id
   AND moved.step_id = (SELECT id FROM public.import_step WHERE code = 'date_consistency')
   AND est_dc.step_id = (SELECT id FROM public.import_step WHERE code = 'establishment')
   AND est_dc.column_name = moved.column_name
   AND ds.definition_id = m.definition_id AND ds.step_id = est_dc.step_id;

UPDATE public.import_data_column AS dc
   SET step_id = (SELECT id FROM public.import_step WHERE code = 'legal_unit'),
       priority = CASE dc.column_name WHEN 'birth_date_raw' THEN 3 WHEN 'death_date_raw' THEN 4
                                      WHEN 'birth_date' THEN 11 WHEN 'death_date' THEN 12 END
 WHERE dc.step_id = (SELECT id FROM public.import_step WHERE code = 'date_consistency');

COMMENT ON FUNCTION import.parse_date(text, public.import_date_format) IS 'The date p_text gives in the form p_format (public.import_date_format), or NULL when it is not in exactly that form or not a real day. Independent of the session DateStyle.';
COMMENT ON FUNCTION import.safe_cast_to_date(text, public.import_date_format) IS 'A date cell read in the job''s form (import.parse_date), with the reason when it cannot be. An empty cell gives no date and no error.';
COMMENT ON FUNCTION import.date_error_text(text, public.import_date_format) IS 'What a row''s error says of a date cell that import.parse_date cannot read in the job''s form: a cell in the form names a day that does not exist ("2010-02-31 is not a real day"); any other names the value and the form.';

END;
