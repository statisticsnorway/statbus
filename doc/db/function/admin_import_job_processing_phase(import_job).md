```sql
CREATE OR REPLACE FUNCTION admin.import_job_processing_phase(job import_job)
 RETURNS boolean
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_current_batch INTEGER;
    v_max_batch INTEGER;
    v_rows_processed INTEGER;
    error_message TEXT;
    error_context TEXT;
    error_detail TEXT;
    error_state TEXT;
    v_failure JSONB;
    v_holistic_step RECORD;
    v_proc_to_call REGPROC;
    v_targets JSONB;
BEGIN
    -- Get the current batch to process (smallest batch_seq that still has unprocessed rows)
    EXECUTE format($$
        SELECT MIN(batch_seq), MAX(batch_seq)
        FROM public.%1$I
        WHERE batch_seq IS NOT NULL AND state = 'processing'
    $$, job.data_table_name) INTO v_current_batch, v_max_batch;

    IF v_current_batch IS NOT NULL THEN
        RAISE DEBUG '[Job %] Processing batch % of % (max).', job.id, v_current_batch, v_max_batch;

        BEGIN
            CALL admin.import_job_process_batch(job, v_current_batch);

            -- Mark all rows in the batch that are not in an error state as 'processed'.
            EXECUTE format($$
                UPDATE public.%1$I
                SET state = 'processed'
                WHERE batch_seq = %2$L AND state != 'error'
            $$, job.data_table_name, v_current_batch);
            GET DIAGNOSTICS v_rows_processed = ROW_COUNT;

            RAISE DEBUG '[Job %] Batch % successfully processed. Marked % non-error rows as processed.',
                job.id, v_current_batch, v_rows_processed;

            -- Increment imported_rows counter directly instead of doing a full table scan.
            UPDATE public.import_job SET imported_rows = imported_rows + v_rows_processed WHERE id = job.id;

        EXCEPTION WHEN OTHERS THEN
            -- Every write of the batch is rolled back (this block is its subtransaction), so no unit
            -- is half written (gwn5mm). A step that failed the batch (SQLSTATE SB001, from
            -- admin.import_job_process_batch) carries its own job error in DETAIL.
            GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT,
                                  error_context = PG_EXCEPTION_CONTEXT,
                                  error_detail = PG_EXCEPTION_DETAIL,
                                  error_state = RETURNED_SQLSTATE;
            RAISE WARNING '[Job %] Error processing batch %: %. Context: %. Rolled back the batch; failing the job.',
                job.id, v_current_batch, error_message, error_context;

            -- Stored once, on the job (import_job.error.processing_failed): the step, the batch and its
            -- rows, what the batches before it imported, and what the database said. The rows get no copy.
            -- The rows of this batch and of the batches after it keep 'processing' and their batch_seq on
            -- purpose: they are not reset to analysed, so the affected batch stays visible on the data page
            -- (owner, gwn5mm).
            v_failure := CASE WHEN error_state = 'SB001' THEN error_detail::jsonb
                              ELSE jsonb_build_object('step', NULL, 'message', error_message, 'sqlstate', error_state,
                                                      'detail', NULLIF(error_detail, ''), 'context', error_context)
                         END;
            EXECUTE format($$
                SELECT %2$L::jsonb || jsonb_build_object(
                           'batch_seq', %3$L::integer,
                           'batch_count', %4$L::integer,
                           'first_row_id', min(dt.row_id),
                           'last_row_id', max(dt.row_id),
                           'imported_rows', (SELECT j.imported_rows FROM public.import_job AS j WHERE j.id = %5$L))
                  FROM public.%1$I AS dt
                 WHERE dt.batch_seq = %3$L AND dt.state = 'processing'
            $$, job.data_table_name /* %1$I */, v_failure /* %2$L */, v_current_batch /* %3$L */,
                v_max_batch /* %4$L */, job.id /* %5$L */)
            INTO v_failure;

            UPDATE public.import_job
            SET error = jsonb_build_object('processing_failed', v_failure)::TEXT,
                state = 'failed'
            WHERE id = job.id;

            RETURN FALSE; -- On error, do not reschedule.
        END;

        RETURN TRUE; -- Batch work was done.
    END IF;

    -- All batches done. Now run holistic process steps (if any).
    -- Two-stage pattern: discovery then execution (same as analysis phase).

    -- Stage 1: Discovery — find next holistic process step that has work
    -- Only the steps this job runs (public.import_job_step.runs).
    v_targets := import.job_steps_that_run(job);

    -- Check if we have a current holistic step in progress (via current_step_code)
    IF job.current_step_code IS NOT NULL THEN
        -- Stage 2: Execution — run the holistic step
        SELECT * INTO v_holistic_step
        FROM jsonb_populate_recordset(NULL::public.import_step, v_targets)
        WHERE code = job.current_step_code;

        IF FOUND AND v_holistic_step.process_procedure IS NOT NULL THEN
            RAISE DEBUG '[Job %] Executing holistic process step: %', job.id, v_holistic_step.code;

            BEGIN
                v_proc_to_call := v_holistic_step.process_procedure;
                -- Holistic steps receive NULL batch_seq
                EXECUTE format('CALL %s($1, $2, $3)', v_proc_to_call) USING job.id, NULL::integer, v_holistic_step.code;
            EXCEPTION WHEN OTHERS THEN
                GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT,
                                      error_context = PG_EXCEPTION_CONTEXT;
                RAISE WARNING '[Job %] Error in holistic process step %: %. Context: %.',
                    job.id, v_holistic_step.code, error_message, error_context;
                UPDATE public.import_job
                SET error = jsonb_build_object('error_in_holistic_process', error_message, 'step', v_holistic_step.code, 'context', error_context)::TEXT,
                    state = 'failed'
                WHERE id = job.id;
                RETURN FALSE;
            END;
        END IF;

        -- Clear current step code but KEEP current_step_priority so next discovery
        -- starts after this step's priority (prevents infinite re-discovery loop).
        UPDATE public.import_job
        SET current_step_code = NULL
        WHERE id = job.id;
        RETURN TRUE;
    END IF;

    -- Stage 1: Find the next holistic process step (by priority)
    SELECT * INTO v_holistic_step
    FROM jsonb_populate_recordset(NULL::public.import_step, v_targets)
    WHERE COALESCE(is_holistic, false) = true
      AND process_procedure IS NOT NULL
      AND priority > COALESCE(job.current_step_priority, 0)
    ORDER BY priority
    LIMIT 1;

    IF FOUND THEN
        -- Set current step, return TRUE (commit fast, then execute next turn)
        UPDATE public.import_job
        SET current_step_code = v_holistic_step.code,
            current_step_priority = v_holistic_step.priority
        WHERE id = job.id;
        RAISE DEBUG '[Job %] Discovered holistic process step: % (priority %)', job.id, v_holistic_step.code, v_holistic_step.priority;
        RETURN TRUE;
    END IF;

    -- No more holistic steps. Processing phase complete.
    -- Clear priority tracker so it's fresh for next job.
    UPDATE public.import_job
    SET current_step_priority = NULL
    WHERE id = job.id;
    RAISE DEBUG '[Job %] No more batches or holistic steps. Phase complete.', job.id;
    RETURN FALSE;
END;
$function$
```
