BEGIN;

CREATE OR REPLACE FUNCTION admin.set_import_job_user_context(job_id integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'admin', 'pg_temp'
AS $function$
DECLARE
    v_email text;
    v_original_claims jsonb;
BEGIN
    -- Save the current user context if any
    v_original_claims := COALESCE(
        nullif(current_setting('request.jwt.claims', true), '')::jsonb,
        '{}'::jsonb
    );
    
    -- Store the original claims for reset
    PERFORM set_config('admin.original_claims', v_original_claims::text, true);

    -- Get the user email from the job
    SELECT u.email INTO v_email
    FROM public.import_job ij
    JOIN auth.user u ON ij.user_id = u.id
    WHERE ij.id = job_id;

    IF v_email IS NOT NULL THEN
        -- Set the user context
        PERFORM auth.set_user_context_from_email(v_email);
        RAISE DEBUG 'Set user context to % for import job %', v_email, job_id;
    ELSE
        RAISE DEBUG 'No user found for import job %, using current context', job_id;
    END IF;
END;
$function$
;

CREATE OR REPLACE FUNCTION admin.reset_import_job_user_context()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'admin', 'pg_temp'
AS $function$
DECLARE
    v_original_claims jsonb;
BEGIN
    -- Get the original claims
    v_original_claims := COALESCE(
        nullif(current_setting('admin.original_claims', true), '')::jsonb,
        '{}'::jsonb
    );

    IF v_original_claims != '{}'::jsonb THEN
        -- Reset to the original claims
        PERFORM auth.use_jwt_claims_in_session(v_original_claims);
        RAISE DEBUG 'Reset user context to original claims';
    ELSE
        -- Clear the user context
        PERFORM auth.reset_session_context();
        RAISE DEBUG 'Cleared user context (no original claims)';
    END IF;
END;
$function$
;

GRANT EXECUTE ON FUNCTION admin.set_import_job_user_context(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION admin.reset_import_job_user_context() TO authenticated;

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

    PERFORM admin.set_import_job_user_context(job_id);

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

                should_reschedule := admin.import_job_analysis_phase(job);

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
            BEGIN
                RAISE DEBUG '[Job %] Approved, transitioning to processing_data.', job_id;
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

                should_reschedule := admin.import_job_processing_phase(job);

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
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_edit_info(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_update_count INT := 0;
BEGIN
    RAISE DEBUG '[Job %] analyse_edit_info (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    -- Get job details (specifically user_id)
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name; -- Assign from the record

    -- Find the step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'edit_info';
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] edit_info step not found in snapshot', p_job_id;
    END IF;

    -- Single-pass update to populate audit info and advance priority for all rows.
    -- This step does not generate errors. It preserves the 'error' state if it was set by a previous step.
    -- The edit_comment is sourced from the 'edit_comment_raw' column if it exists in the data table;
    -- otherwise, it falls back to the job-level default edit_comment.
    DECLARE
        v_has_edit_comment_raw BOOLEAN;
        v_comment_expression TEXT;
    BEGIN
        SELECT EXISTS (
            SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = v_data_table_name AND column_name = 'edit_comment_raw'
        ) INTO v_has_edit_comment_raw;

        IF v_has_edit_comment_raw THEN
            v_comment_expression := format('COALESCE(dt.edit_comment_raw, %L)', v_job.edit_comment);
        ELSE
            v_comment_expression := format('%L', v_job.edit_comment);
        END IF;

        v_sql := format($$
            UPDATE public.%1$I dt SET
                edit_by_user_id = %2$L,
                edit_at = statement_timestamp(),
                edit_comment = %3$s,
                last_completed_priority = %4$L,
                state = CASE WHEN dt.state = 'error' THEN 'error'::public.import_data_state ELSE 'analysing'::public.import_data_state END
            WHERE dt.batch_seq = $1;
        $$, v_data_table_name, v_job.user_id, v_comment_expression, v_step.priority);

        RAISE DEBUG '[Job %] analyse_edit_info: Updating all rows in batch: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
    END;
    GET DIAGNOSTICS v_update_count = ROW_COUNT;
    RAISE DEBUG '[Job %] analyse_edit_info: Processed % rows in single pass.', p_job_id, v_update_count;

    RAISE DEBUG '[Job %] analyse_edit_info (Batch): Finished analysis for batch.', p_job_id;
END;
$procedure$
;

END;
