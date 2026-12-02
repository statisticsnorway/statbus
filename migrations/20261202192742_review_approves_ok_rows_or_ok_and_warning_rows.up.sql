-- Migration 20261202192742: review approves OK rows only, or OK and warning rows (q1xhg4)
--
-- A job in review is approved for its OK rows (rows with neither error nor warning) or for its
-- OK and warning rows (as Approve did before). Approved for OK rows, its analysed rows with a
-- warning are held back: action skip, state error, no error of their own, warnings kept.
BEGIN;

CREATE TYPE public.import_job_approved_rows AS ENUM ('ok', 'ok_and_warning');
COMMENT ON TYPE public.import_job_approved_rows IS 'Which rows the person reviewing an import job approved for processing:
- ok: only rows with neither error nor warning. Rows with a warning are held back (action skip, state error, no error of their own, warnings kept) so they can be fixed and loaded again.
- ok_and_warning: rows with no error, with or without a warning.
Rows with an error are processed under neither.';

ALTER TABLE public.import_job
    ADD COLUMN approved_rows public.import_job_approved_rows,
    ADD COLUMN approved_by_user_id integer REFERENCES auth.user(id) ON DELETE SET NULL,
    ADD COLUMN held_back_warning_row_count integer;
COMMENT ON COLUMN public.import_job.approved_rows IS 'Which rows the review approved (public.import_job_approved_rows); NULL until the job is approved. An approval that names no rows approves ok_and_warning.';
COMMENT ON COLUMN public.import_job.approved_by_user_id IS 'The user who approved the job, and with it chose approved_rows.';
COMMENT ON COLUMN public.import_job.held_back_warning_row_count IS 'Rows with a warning held back because the job was approved for its OK rows only (action skip, state error, no error, warnings kept in its data table); 0 when approved for OK and warning rows, NULL before approval. error_count does not include them.';
CREATE INDEX ix_import_job_approved_by_user_id ON public.import_job (approved_by_user_id);

CREATE OR REPLACE FUNCTION admin.import_job_state_change_before()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_timestamp TIMESTAMPTZ := now();
    v_row_count INTEGER;
BEGIN
    -- Record timestamps for state changes if not already recorded
    IF NEW.state = 'preparing_data' AND NEW.preparing_data_at IS NULL THEN
        NEW.preparing_data_at := v_timestamp;
    END IF;

    IF NEW.state = 'analysing_data' AND NEW.analysis_start_at IS NULL THEN
        NEW.analysis_start_at := v_timestamp;
    END IF;

    -- Set stop timestamps when transitioning *out* of a processing state
    IF OLD.state = 'analysing_data' AND NEW.state != OLD.state AND NEW.analysis_stop_at IS NULL THEN
        NEW.analysis_stop_at := v_timestamp;
        -- Compute final analysis speed here, since the progress trigger won't fire
        -- (it watches UPDATE OF analysis_stop_at, but this is a BEFORE trigger on UPDATE OF state)
        IF NEW.analysis_start_at IS NOT NULL AND NEW.total_rows > 0 THEN
            NEW.analysis_rows_per_sec := CASE
                WHEN EXTRACT(EPOCH FROM (NEW.analysis_stop_at - NEW.analysis_start_at)) <= 0 THEN 0
                ELSE ROUND((NEW.total_rows::numeric / EXTRACT(EPOCH FROM (NEW.analysis_stop_at - NEW.analysis_start_at))), 2)
            END;
        END IF;
    END IF;

    IF OLD.state = 'processing_data' AND NEW.state != OLD.state AND NEW.processing_stop_at IS NULL THEN
        NEW.processing_stop_at := v_timestamp;
        -- Compute final processing speed here for the same reason
        IF NEW.processing_start_at IS NOT NULL AND NEW.imported_rows > 0 THEN
            NEW.import_rows_per_sec := CASE
                WHEN EXTRACT(EPOCH FROM (NEW.processing_stop_at - NEW.processing_start_at)) <= 0 THEN 0
                ELSE ROUND((NEW.imported_rows::numeric / EXTRACT(EPOCH FROM (NEW.processing_stop_at - NEW.processing_start_at))), 2)
            END;
        END IF;
    END IF;

    -- Record timestamps for approval/rejection states
    IF NEW.state = 'approved' AND NEW.changes_approved_at IS NULL THEN
        NEW.changes_approved_at := v_timestamp;
    END IF;

    -- Who approved, and which rows (public.import_job.approved_rows). An approval that does not
    -- name its rows approves the OK and warning rows, as Approve did before the choice existed.
    IF NEW.state = 'approved' AND OLD.state IS DISTINCT FROM 'approved' THEN
        NEW.approved_rows := COALESCE(NEW.approved_rows, 'ok_and_warning');
        NEW.approved_by_user_id := COALESCE(NEW.approved_by_user_id, auth.uid());
    END IF;

    IF NEW.state = 'rejected' AND NEW.changes_rejected_at IS NULL THEN
        NEW.changes_rejected_at := v_timestamp;
    END IF;

    -- When a job is finished, waiting, or rejected, it is no longer actively processing a step.
    -- Clear the current step tracking fields.
    IF NEW.state IN ('waiting_for_review', 'finished', 'rejected') THEN
        NEW.current_step_code := NULL;
        NEW.current_step_priority := NULL;

        -- When a job is finished or rejected, it's done. The performance index will be dropped with the table.
        IF NEW.state IN ('finished', 'rejected') THEN
            RAISE DEBUG '[Job %] State is now %, performance index will be dropped with table.', NEW.id, NEW.state;
        END IF;
    END IF;

    -- Record start timestamp for processing_data state
    IF NEW.state = 'processing_data' AND NEW.processing_start_at IS NULL THEN
        NEW.processing_start_at := v_timestamp;
    END IF;

    -- Derive total_rows when state changes from waiting_for_upload to upload_completed
    IF OLD.state = 'waiting_for_upload' AND NEW.state = 'upload_completed' THEN
        -- Count rows in the upload table
        EXECUTE format('SELECT COUNT(*) FROM public.%I', NEW.upload_table_name) INTO v_row_count;
        NEW.total_rows := v_row_count;

        -- Calculate total weighted steps now that total_rows is known
        IF NEW.max_analysis_priority IS NOT NULL AND v_row_count > 0 THEN
            NEW.total_analysis_steps_weighted := v_row_count * NEW.max_analysis_priority;
        END IF;

        -- Set priority using the dedicated sequence
        -- Lower values = higher priority, so earlier jobs get lower sequence values
        -- This ensures jobs are processed in the order they were created
        NEW.priority := nextval('public.import_job_priority_seq')::integer;

        RAISE DEBUG 'Set total_rows to % and calculated total weighted steps for import job %', v_row_count, NEW.id;
    END IF;

    RETURN NEW;
END;
$function$;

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
                -- with a warning are held back, so they can be fixed and loaded again. Like every row
                -- that does not go in, a held-back row ends with action skip and state error; it has
                -- no error of its own, and keeps its warnings.
                IF job.approved_rows = 'ok' THEN
                    EXECUTE format($$
                        UPDATE public.%I
                        SET action = 'skip', state = 'error', batch_seq = NULL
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

CREATE OR REPLACE FUNCTION admin.import_job_progress_update()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    -- Update last_progress_update timestamp when progress changes
    IF OLD.imported_rows IS DISTINCT FROM NEW.imported_rows OR OLD.completed_analysis_steps_weighted IS DISTINCT FROM NEW.completed_analysis_steps_weighted THEN
        NEW.last_progress_update := clock_timestamp();
    END IF;

    -- Calculate analysis_completed_pct using weighted steps for more granular progress
    IF NEW.total_analysis_steps_weighted IS NULL OR NEW.total_analysis_steps_weighted = 0 THEN
        NEW.analysis_completed_pct := 0;
    ELSE
        NEW.analysis_completed_pct := ROUND((NEW.completed_analysis_steps_weighted::numeric / NEW.total_analysis_steps_weighted::numeric) * 100, 2);
    END IF;

    -- Calculate analysis_rows_per_sec. This is only meaningful once the phase is complete.
    IF NEW.analysis_stop_at IS NOT NULL AND NEW.analysis_start_at IS NOT NULL AND NEW.total_rows > 0 THEN
        NEW.analysis_rows_per_sec := CASE
            WHEN EXTRACT(EPOCH FROM (NEW.analysis_stop_at - NEW.analysis_start_at)) <= 0 THEN 0
            ELSE ROUND((NEW.total_rows::numeric / EXTRACT(EPOCH FROM (NEW.analysis_stop_at - NEW.analysis_start_at))), 2)
        END;
    ELSE
        NEW.analysis_rows_per_sec := 0;
    END IF;

    -- Calculate import_completed_pct: fraction of importable rows (excluding errors and rows held back by review) that are imported.
    -- Use NULLIF to avoid division by zero when all rows have errors.
    IF NEW.total_rows IS NULL OR NEW.total_rows = 0 THEN
        NEW.import_completed_pct := 0;
    ELSE
        NEW.import_completed_pct := ROUND((NEW.imported_rows::numeric / NULLIF(NEW.total_rows - NEW.error_count - COALESCE(NEW.held_back_warning_row_count, 0), 0)::numeric) * 100, 2);
    END IF;

    -- Calculate import_rows_per_sec (still based on fully processed rows)
    IF NEW.imported_rows = 0 OR NEW.processing_start_at IS NULL THEN
        NEW.import_rows_per_sec := 0;
    ELSIF NEW.state = 'finished' AND NEW.processing_stop_at IS NOT NULL THEN
        NEW.import_rows_per_sec := CASE
            WHEN EXTRACT(EPOCH FROM (NEW.processing_stop_at - NEW.processing_start_at)) <= 0 THEN 0
            ELSE ROUND((NEW.imported_rows::numeric / EXTRACT(EPOCH FROM (NEW.processing_stop_at - NEW.processing_start_at))), 2)
        END;
    ELSE
        NEW.import_rows_per_sec := CASE
            WHEN EXTRACT(EPOCH FROM (COALESCE(NEW.last_progress_update, clock_timestamp()) - NEW.processing_start_at)) <= 0 THEN 0
            ELSE ROUND((NEW.imported_rows::numeric / EXTRACT(EPOCH FROM (COALESCE(NEW.last_progress_update, clock_timestamp()) - NEW.processing_start_at))), 2)
        END;
    END IF;

    RETURN NEW;
END;
$function$;

END;
