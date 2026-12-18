```sql
CREATE OR REPLACE PROCEDURE admin.import_job_process_batch(IN job import_job, IN p_batch_seq integer)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    targets JSONB;
    target_rec RECORD;
    proc_to_call REGPROC;
    error_message TEXT;
    v_should_disable_triggers BOOLEAN;
    v_step_error TEXT;
    -- The step running when the batch failed; a local variable keeps its value when the block's
    -- subtransaction is rolled back.
    v_step TEXT;
    v_message TEXT;
    v_sqlstate TEXT;
    v_detail TEXT;
    v_context TEXT;
BEGIN
    RAISE DEBUG '[Job %] Processing batch_seq % through all process steps.', job.id, p_batch_seq;
    -- Only the steps this job runs (public.import_job_step.runs).
    targets := import.job_steps_that_run(job);

    -- Check if the batch contains any operations that are not simple inserts.
    EXECUTE format(
        'SELECT EXISTS(SELECT 1 FROM public.%I dt WHERE dt.batch_seq = $1 AND dt.operation IS DISTINCT FROM %L)',
        job.data_table_name,
        'insert'
    )
    INTO v_should_disable_triggers
    USING p_batch_seq;

    IF v_should_disable_triggers THEN
        RAISE DEBUG '[Job %] Batch contains updates/replaces. Disabling FK triggers.', job.id;
        CALL admin.disable_temporal_triggers();
    ELSE
        RAISE DEBUG '[Job %] Batch is insert-only. Skipping trigger disable/enable.', job.id;
    END IF;

    BEGIN
    FOR target_rec IN SELECT * FROM jsonb_populate_recordset(NULL::public.import_step, targets) ORDER BY priority
    LOOP
        -- Skip holistic steps — they run once after all batches, not per-batch
        IF COALESCE(target_rec.is_holistic, false) THEN
            CONTINUE;
        END IF;

        proc_to_call := target_rec.process_procedure;
        IF proc_to_call IS NULL THEN
            CONTINUE;
        END IF;

        RAISE DEBUG '[Job %] Batch processing: Calling % for step %', job.id, proc_to_call, target_rec.code;

        v_step := target_rec.code;
        -- The caller runs the batch in one subtransaction: an error rolls back the entire batch.
        EXECUTE format('CALL %s($1, $2, $3)', proc_to_call) USING job.id, p_batch_seq, target_rec.code;

        -- A step that records its error on the job (import_job.error) instead of raising fails the
        -- batch the same way as one that raises.
        SELECT j.error INTO v_step_error FROM public.import_job AS j WHERE j.id = job.id;
        IF v_step_error IS NOT NULL THEN
            RAISE EXCEPTION '%', v_step_error;
        END IF;
    END LOOP;
    v_step := NULL;
    EXCEPTION WHEN OTHERS THEN
        -- The batch fails with what the database said and the step it said it in, as SQLSTATE SB001
        -- whose DETAIL is that failure as jsonb; admin.import_job_processing_phase stores it on the job
        -- (import_job.error.processing_failed) and rolls back every write of the batch (gwn5mm).
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT,
                                v_sqlstate = RETURNED_SQLSTATE,
                                v_detail = PG_EXCEPTION_DETAIL,
                                v_context = PG_EXCEPTION_CONTEXT;
        RAISE EXCEPTION 'Step % failed batch %: %', COALESCE(v_step, '-'), p_batch_seq, v_message
            USING ERRCODE = 'SB001',
                  DETAIL = jsonb_build_object(
                      'step', v_step,
                      'message', v_message,
                      'sqlstate', v_sqlstate,
                      'detail', NULLIF(v_detail, ''),
                      'context', NULLIF(v_context, ''))::TEXT;
    END;

    -- Re-enable triggers if they were disabled.
    IF v_should_disable_triggers THEN
        RAISE DEBUG '[Job %] Re-enabling FK triggers.', job.id;
        CALL admin.enable_temporal_triggers();
    END IF;

    RAISE DEBUG '[Job %] Batch processing complete.', job.id;
END;
$procedure$
```
