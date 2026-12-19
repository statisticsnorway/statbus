BEGIN;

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

    -- A job in review holds every later job, by design: jobs can depend on each other (a later file
    -- may update the units an earlier one adds) and nothing analyses the dependencies between jobs,
    -- so processing waits until the review is resolved by approving or rejecting that job.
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

                job := admin.import_job_set_state(job, 'analysing_data');
                should_reschedule := TRUE;
            END;

        WHEN 'analysing_data' THEN
            DECLARE
                v_completed_steps_weighted BIGINT;
                v_old_step_code TEXT;
                v_error_count INTEGER;
                v_warning_count INTEGER;
                v_date_failure TEXT;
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
                    -- A row whose founding row (its unit's first row in the file) has a warning depends
                    -- on it: approved for its OK rows, the founding row is held back, and the unit's later
                    -- rows cannot be imported without it (gwn5mm). The row says so with a warning of its
                    -- own, so "Approve OK rows" holds it back with its founding row and counts it out.
                    -- A dependent row carries its founding row's warning (as it carries its error, see
                    -- import.propagate_fatal_error_to_entity_batch), keyed by founding_row_id, so approving
                    -- OK rows never processes a row without its founding row.
                    EXECUTE format($$
                      UPDATE public.%1$I AS dt
                         SET warnings = COALESCE(dt.warnings, '{}'::jsonb) || jsonb_build_object(
                               'founding_row_id',
                               format('Warning propagated from founding row %%s', f.row_id))
                        FROM public.%1$I AS f
                       WHERE f.row_id = dt.founding_row_id
                         AND f.row_id <> dt.row_id
                         AND f.action = 'use'
                         AND f.warnings IS NOT NULL AND f.warnings <> '{}'::jsonb
                         AND dt.action = 'use'
                    $$, job.data_table_name /* %1$I */);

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

                    -- Analysis has found every problem of the file in one round, each date read once
                    -- by the step that owns its column. A date that could not be read fails the whole
                    -- job now, whatever its review setting, so no row of it is reviewed or imported
                    -- (import.job_date_failure_message).
                    v_date_failure := import.job_date_failure_message(job);
                    IF v_date_failure IS NOT NULL THEN
                        -- Analysis has ended, as for any job: its rows without errors are analysed.
                        -- Only then does the job fail, so no row reads as still being analysed.
                        EXECUTE format($$UPDATE public.%I SET state = %L WHERE state = %L AND action = 'use'$$, job.data_table_name, 'analysed'::public.import_data_state, 'analysing'::public.import_data_state);
                        UPDATE public.import_job
                        -- A job's error is JSON; its "error" is the message shown (JobErrorDisplay).
                        SET error = jsonb_build_object('error', v_date_failure)::text, state = 'failed'
                        WHERE id = job.id
                        RETURNING * INTO job;
                        should_reschedule := FALSE;
                    ELSIF job.review = 'always'
                       OR (job.review = 'if_errors' AND v_error_count > 0)
                       OR (job.review = 'if_warnings_or_errors' AND (v_error_count > 0 OR v_warning_count > 0))
                    THEN
                        RAISE DEBUG '[Job %] Updating data rows from analysing to analysed in table % for review', job_id, job.data_table_name;
                        EXECUTE format($$UPDATE public.%I SET state = %L WHERE state = %L AND action = 'use'$$, job.data_table_name, 'analysed'::public.import_data_state, 'analysing'::public.import_data_state);
                        job := admin.import_job_set_state(job, 'waiting_for_review');
                        RAISE DEBUG '[Job %] Analysis complete, waiting for review.', job_id;
                    ELSE
                        RAISE DEBUG '[Job %] Assigning batch_seq and transitioning rows to processing in table %', job_id, job.data_table_name;
                        -- Every 'use' row becomes 'processing' with its batch_seq now; a row whose batch fails
                        -- or never runs keeps them on purpose (see admin.import_job_processing_phase).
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
$procedure$;

END;
