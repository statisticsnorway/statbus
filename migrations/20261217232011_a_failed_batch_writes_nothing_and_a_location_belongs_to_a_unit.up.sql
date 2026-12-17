BEGIN;

-- gwn5mm: a batch that fails writes nothing. A step that fails records its error on the job instead of
-- raising, so the batch went on and committed what the earlier steps wrote: a failed import left
-- enterprises without a unit and locations without a unit (dev and demo each hold 22 and 2), and the
-- next import of the same file collided with those locations. The batch now raises when a step fails,
-- and admin.import_job_processing_phase rolls the whole batch back.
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

        -- The caller runs the batch in one subtransaction: an error rolls back the entire batch.
        EXECUTE format('CALL %s($1, $2, $3)', proc_to_call) USING job.id, p_batch_seq, target_rec.code;

        -- A step that fails records its error on the job (import_job.error) instead of raising. The
        -- batch then stops here and raises, so admin.import_job_processing_phase rolls back every
        -- write of the batch, the earlier steps' included, and records the step's error (gwn5mm).
        SELECT j.error INTO v_step_error FROM public.import_job AS j WHERE j.id = job.id;
        IF v_step_error IS NOT NULL THEN
            RAISE EXCEPTION 'Step % failed the batch: %', target_rec.code, v_step_error
                USING ERRCODE = 'SB001', DETAIL = v_step_error;
        END IF;
    END LOOP;

    -- Re-enable triggers if they were disabled.
    IF v_should_disable_triggers THEN
        RAISE DEBUG '[Job %] Re-enabling FK triggers.', job.id;
        CALL admin.enable_temporal_triggers();
    END IF;

    RAISE DEBUG '[Job %] Batch processing complete.', job.id;
END;
$procedure$;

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
            RAISE WARNING '[Job %] Error processing batch %: %. Context: %. Rolled back the batch; marking its rows as error and failing job.',
                job.id, v_current_batch, error_message, error_context;

            -- The batch's rows that were to be imported say why; rows already in error keep their own.
            EXECUTE format($$
                UPDATE public.%1$I
                SET state = 'error', errors = COALESCE(errors, '{}'::jsonb) || %2$L
                WHERE batch_seq = %3$L AND action = 'use'
            $$, job.data_table_name,
                CASE WHEN error_state = 'SB001' THEN error_detail::jsonb
                     ELSE jsonb_build_object('process_batch_error', error_message, 'context', error_context)
                END,
                v_current_batch);

            -- The job counts the rows in error, those of the failed batch included, as analysis counts
            -- them (import_job.error_count).
            EXECUTE format($$
                UPDATE public.import_job AS j
                   SET error_count = (SELECT count(*) FROM public.%1$I AS dt WHERE dt.state = 'error')
                 WHERE j.id = %2$L
            $$, job.data_table_name /* %1$I */, job.id /* %2$L */);

            UPDATE public.import_job
            SET error = CASE WHEN error_state = 'SB001' THEN error_detail
                             ELSE jsonb_build_object('error_in_processing_batch', error_message, 'context', error_context)::TEXT
                        END,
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
$function$;

-- Removes what failed imports left behind: locations that belong to no unit and enterprises that have
-- no legal unit and no establishment. Both are invisible (no statistical unit shows them) and block a
-- later import of the same units. Called by this migration before the location CHECK below is added;
-- kept so its test can run it on rows seeded as a failed job left them.
CREATE PROCEDURE admin.delete_unitless_locations_and_enterprises()
LANGUAGE plpgsql AS $delete_unitless_locations_and_enterprises$
BEGIN
    DELETE FROM public.location AS l
     WHERE l.legal_unit_id IS NULL AND l.establishment_id IS NULL;
    DELETE FROM public.enterprise AS en
     WHERE NOT EXISTS (SELECT 1 FROM public.legal_unit AS lu WHERE lu.enterprise_id = en.id)
       AND NOT EXISTS (SELECT 1 FROM public.establishment AS es WHERE es.enterprise_id = en.id);
END;
$delete_unitless_locations_and_enterprises$;
COMMENT ON PROCEDURE admin.delete_unitless_locations_and_enterprises() IS
'Removes locations that belong to no unit and enterprises with no legal unit and no establishment: what a failed import batch left behind before admin.import_job_processing_phase rolled failed batches back (gwn5mm).';

CALL admin.delete_unitless_locations_and_enterprises();

-- A location belongs to one unit, as a contact does ("One and only one statistical unit id must be set").
ALTER TABLE public.location
    ADD CONSTRAINT "location belongs to one unit" CHECK (num_nonnulls(establishment_id, legal_unit_id) = 1);

-- An enterprise with no unit is not refused by a constraint: its units point to it, not it to them, and a
-- dump is restored table by table (enterprise before legal_unit and establishment, each in its own
-- transaction), so even a deferred check would refuse a valid database. The batch rollback above keeps
-- imports from leaving one.

END;
