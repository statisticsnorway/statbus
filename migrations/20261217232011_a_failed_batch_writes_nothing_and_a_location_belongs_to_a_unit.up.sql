BEGIN;

-- gwn5mm: a batch that fails writes nothing. A step that fails records its error on the job instead of
-- raising, so the batch went on and committed what the earlier steps wrote: a failed import left
-- enterprises without a unit and locations without a unit (dev and demo each hold 22 and 2), and the
-- next import of the same file collided with those locations. The batch now raises when a step fails,
-- and admin.import_job_processing_phase rolls the whole batch back.
--
-- The failure is stored once, on the job, as import_job.error = {"processing_failed": {...}} (see
-- COMMENT ON COLUMN public.import_job.error below); the rows get no copy and keep their state. The
-- batches before the failing one stay imported: processing runs in batches for speed, so an import
-- that stops is partial by design, and analysis is what keeps a row error out of processing.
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

-- A step that fails re-raises: its error rolls back the batch and is stored once on the job, with its
-- SQLSTATE and context, instead of the step writing a copy to each row of the batch and its own job
-- error (gwn5mm). Only the exception handlers change.
CREATE OR REPLACE PROCEDURE import.process_activity(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    error_message TEXT;
    v_job_mode public.import_mode;
    v_select_lu_id_expr TEXT;
    v_select_est_id_expr TEXT;
    v_source_view_name TEXT;
    v_relevant_rows_count INT;
    v_merge_mode sql_saga.temporal_merge_mode;
BEGIN
    RAISE DEBUG '[Job %] process_activity (Batch) for step_code %: Starting operation for batch_seq %', p_job_id, p_step_code, p_batch_seq;

    -- Get job details
    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    SELECT * INTO v_definition FROM jsonb_populate_record(NULL::public.import_definition, v_job.definition_snapshot->'import_definition');
    IF v_definition IS NULL THEN RAISE EXCEPTION '[Job %] Failed to load import_definition from snapshot', p_job_id; END IF;

    -- Get step details
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] process_activity: Step with code % not found in snapshot.', p_job_id, p_step_code; END IF;

    v_job_mode := v_definition.mode;

    -- Select the correct parent unit ID column based on job mode, or NULL if not applicable.
    IF v_job_mode = 'legal_unit' THEN
        v_select_lu_id_expr := 'dt.legal_unit_id';
        v_select_est_id_expr := 'NULL::INTEGER';
    ELSIF v_job_mode = 'establishment_formal' THEN
        v_select_lu_id_expr := 'NULL::INTEGER';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSIF v_job_mode = 'establishment_informal' THEN
        v_select_lu_id_expr := 'NULL::INTEGER';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSE
        RAISE EXCEPTION '[Job %] process_activity: Unhandled job mode % for unit ID selection.', p_job_id, v_job_mode;
    END IF;

    -- Create an updatable view over the relevant data for this step
    v_source_view_name := 'temp_act_source_view_' || p_step_code;
    IF p_step_code = 'primary_activity' THEN
        v_sql := format($$
            CREATE OR REPLACE TEMP VIEW %1$I AS
            SELECT
                dt.row_id,
                dt.founding_row_id,
                dt.primary_activity_id AS id,
                %2$s AS legal_unit_id,
                %3$s AS establishment_id,
                'primary'::public.activity_type AS type,
                dt.primary_activity_category_id AS category_id,
                dt.valid_from,
                dt.valid_to,
                dt.valid_until,
                dt.data_source_id,
                dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
                dt.errors, dt.merge_status
            FROM public.%4$I dt
            WHERE dt.batch_seq = %5$L
              AND dt.action = 'use'
              AND dt.primary_activity_category_id IS NOT NULL
              AND NULLIF(dt.primary_activity_category_code_raw, '') IS NOT NULL;
        $$,
            v_source_view_name,    /* %1$I */
            v_select_lu_id_expr,   /* %2$s */
            v_select_est_id_expr,  /* %3$s */
            v_data_table_name,     /* %4$I */
            p_batch_seq            /* %5$L */
        );

    ELSIF p_step_code = 'secondary_activity' THEN
        v_sql := format($$
            CREATE OR REPLACE TEMP VIEW %1$I AS
            SELECT
                dt.row_id,
                dt.founding_row_id,
                dt.secondary_activity_id AS id,
                %2$s AS legal_unit_id,
                %3$s AS establishment_id,
                'secondary'::public.activity_type AS type,
                dt.secondary_activity_category_id AS category_id,
                dt.valid_from,
                dt.valid_to,
                dt.valid_until,
                dt.data_source_id,
                dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
                dt.errors, dt.merge_status
            FROM public.%4$I dt
            WHERE dt.batch_seq = %5$L
              AND dt.action = 'use'
              AND dt.secondary_activity_category_id IS NOT NULL
              AND NULLIF(dt.secondary_activity_category_code_raw, '') IS NOT NULL;
        $$,
            v_source_view_name,    /* %1$I */
            v_select_lu_id_expr,   /* %2$s */
            v_select_est_id_expr,  /* %3$s */
            v_data_table_name,     /* %4$I */
            p_batch_seq            /* %5$L */
        );
    ELSE
        RAISE EXCEPTION '[Job %] process_activity: Invalid step_code %.', p_job_id, p_step_code;
    END IF;

    RAISE DEBUG '[Job %] process_activity: Creating temp source view %s with SQL: %', p_job_id, v_source_view_name, v_sql;
    EXECUTE v_sql;

    v_sql := format('SELECT count(*) FROM %I', v_source_view_name);
    RAISE DEBUG '[Job %] process_activity: Counting relevant rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_relevant_rows_count;
    IF v_relevant_rows_count = 0 THEN
        RAISE DEBUG '[Job %] process_activity: No usable activity data in this batch for step %. Skipping.', p_job_id, p_step_code;
        RETURN;
    END IF;

    RAISE DEBUG '[Job %] process_activity: Calling sql_saga.temporal_merge for % rows (step: %).', p_job_id, v_relevant_rows_count, p_step_code;

    BEGIN
        -- Determine merge mode from job strategy
        v_merge_mode := CASE v_job.strategy
            WHEN 'insert_or_update' THEN 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode
            WHEN 'update_only' THEN 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- dbmsxy: the strategy gates the unit (import.analyse_external_idents skips a row whose unit does not exist); an activity is a piece of an existing unit, inserted or updated
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- Default to safer patch for other cases
        END;
        RAISE DEBUG '[Job %] process_activity: Determined merge mode % from strategy %', p_job_id, v_merge_mode, v_job.strategy;

        CALL sql_saga.temporal_merge(
            target_table => 'public.activity'::regclass,
            source_table => v_source_view_name::regclass,
            primary_identity_columns => ARRAY['id'],
            natural_identity_columns => ARRAY['legal_unit_id', 'establishment_id', 'type'],
            mode => v_merge_mode,
            row_id_column => 'row_id',
            founding_id_column => 'founding_row_id',
            update_source_with_identity => true,
            update_source_with_feedback => true,
            feedback_status_column => 'merge_status',
            feedback_status_key => p_step_code,
            feedback_error_column => 'errors',
            feedback_error_key => p_step_code
        );

        v_sql := format($$ SELECT count(*) FROM public.%1$I dt WHERE dt.batch_seq = %3$L AND dt.errors->%2$L IS NOT NULL $$,
            v_data_table_name, /* %1$I */
            p_step_code,       /* %2$L */
            p_batch_seq        /* %3$L */
        );
        RAISE DEBUG '[Job %] process_activity: Counting merge errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count;

        v_sql := format($$
            UPDATE public.%1$I dt SET
                state = (CASE WHEN dt.errors ? %3$L THEN 'error' ELSE 'processing' END)::public.import_data_state
            FROM %2$I v
            WHERE dt.row_id = v.row_id;
        $$,
            v_data_table_name,  /* %1$I */
            v_source_view_name, /* %2$I */
            p_step_code         /* %3$L */
        );
        RAISE DEBUG '[Job %] process_activity: Updating state post-merge with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        v_update_count := v_update_count - v_error_count;

        RAISE DEBUG '[Job %] process_activity: Merge finished for step %. Success: %, Errors: %', p_job_id, p_step_code, v_update_count, v_error_count;

    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
        RAISE WARNING '[Job %] process_activity: Error during temporal_merge for step %: %. SQLSTATE: %', p_job_id, p_step_code, error_message, SQLSTATE;
        -- The batch is one subtransaction (admin.import_job_process_batch): re-raised, the error
        -- rolls back every write of the batch and is stored once on the job, with its SQLSTATE and
        -- context, as import_job.error.processing_failed (gwn5mm). Rows get no copy of it.
        RAISE;
    END;

    RAISE DEBUG '[Job %] process_activity (Batch): Finished for step %. Total Processed: %, Errors: %',
        p_job_id, p_step_code, v_update_count + v_error_count, v_error_count;
END;
$procedure$;

CREATE OR REPLACE PROCEDURE import.process_contact(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    error_message TEXT;
    v_job_mode public.import_mode;
    v_select_lu_id_expr TEXT;
    v_select_est_id_expr TEXT;
    v_source_view_name TEXT;
    v_relevant_rows_count INT;
    v_merge_mode sql_saga.temporal_merge_mode;
BEGIN
    RAISE DEBUG '[Job %] process_contact (Batch): Starting operation for batch_seq %', p_job_id, p_batch_seq;

    -- Get job details
    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    SELECT * INTO v_definition FROM jsonb_populate_record(NULL::public.import_definition, v_job.definition_snapshot->'import_definition');
    IF v_definition IS NULL THEN RAISE EXCEPTION '[Job %] Failed to load import_definition from snapshot', p_job_id; END IF;

    -- Get step details
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] process_contact: Step with code % not found in snapshot.', p_job_id, p_step_code; END IF;

    v_job_mode := v_definition.mode;

    -- Select the correct parent unit ID column based on job mode, or NULL if not applicable.
    IF v_job_mode = 'legal_unit' THEN
        v_select_lu_id_expr := 'dt.legal_unit_id';
        v_select_est_id_expr := 'NULL::INTEGER';
    ELSIF v_job_mode = 'establishment_formal' THEN
        v_select_lu_id_expr := 'NULL::INTEGER';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSIF v_job_mode = 'establishment_informal' THEN
        v_select_lu_id_expr := 'NULL::INTEGER';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSE
        RAISE EXCEPTION '[Job %] process_contact: Unhandled job mode % for unit ID selection.', p_job_id, v_job_mode;
    END IF;

    -- Create an updatable view over the relevant data for this step
    v_source_view_name := 'temp_contact_source_view';
    v_sql := format($$
        CREATE OR REPLACE TEMP VIEW %1$I AS
        SELECT
            dt.row_id,
            dt.founding_row_id,
            dt.contact_id AS id,
            %2$s AS legal_unit_id,
            %3$s AS establishment_id,
            dt.valid_from,
            dt.valid_to,
            dt.valid_until,
            dt.web_address, dt.email_address, dt.phone_number, dt.landline, dt.mobile_number, dt.fax_number,
            dt.data_source_id,
            dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
            dt.errors, dt.merge_status
        FROM public.%4$I dt
        WHERE dt.batch_seq = %5$L
          AND dt.action = 'use'
          -- Only process rows that have some actual contact data
          AND (dt.web_address IS NOT NULL OR dt.email_address IS NOT NULL OR dt.phone_number IS NOT NULL OR dt.landline IS NOT NULL OR dt.mobile_number IS NOT NULL OR dt.fax_number IS NOT NULL);
    $$,
        v_source_view_name,    /* %1$I */
        v_select_lu_id_expr,   /* %2$s */
        v_select_est_id_expr,  /* %3$s */
        v_data_table_name,     /* %4$I */
        p_batch_seq            /* %5$L */
    );
    RAISE DEBUG '[Job %] process_contact: Creating temp source view %s with SQL: %', p_job_id, v_source_view_name, v_sql;
    EXECUTE v_sql;

    v_sql := format('SELECT count(*) FROM %I', v_source_view_name);
    RAISE DEBUG '[Job %] process_contact: Counting relevant rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_relevant_rows_count;
    IF v_relevant_rows_count = 0 THEN
        RAISE DEBUG '[Job %] process_contact: No usable contact data in this batch for step %. Skipping.', p_job_id, p_step_code;
        RETURN;
    END IF;

    RAISE DEBUG '[Job %] process_contact: Calling sql_saga.temporal_merge for % rows.', p_job_id, v_relevant_rows_count;

    BEGIN
        -- Determine merge mode from job strategy
        v_merge_mode := CASE v_job.strategy
            WHEN 'insert_or_update' THEN 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode
            WHEN 'update_only' THEN 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- dbmsxy: the strategy gates the unit (import.analyse_external_idents skips a row whose unit does not exist); a contact is a piece of an existing unit, inserted or updated
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- Default to safer patch for other cases
        END;
        RAISE DEBUG '[Job %] process_contact: Determined merge mode % from strategy %', p_job_id, v_merge_mode, v_job.strategy;

        CALL sql_saga.temporal_merge(
            target_table => 'public.contact'::regclass,
            source_table => v_source_view_name::regclass,
            primary_identity_columns => ARRAY['id'],
            natural_identity_columns => ARRAY['legal_unit_id', 'establishment_id'],
            mode => v_merge_mode,
            row_id_column => 'row_id',
            founding_id_column => 'founding_row_id',
            update_source_with_identity => true,
            update_source_with_feedback => true,
            feedback_status_column => 'merge_status',
            feedback_status_key => 'contact',
            feedback_error_column => 'errors',
            feedback_error_key => 'contact'
        );

        v_sql := format($$ SELECT count(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.errors->'contact' IS NOT NULL $$, v_data_table_name);
        RAISE DEBUG '[Job %] process_contact: Counting merge errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;

        v_sql := format($$
            UPDATE public.%1$I dt SET
                state = CASE WHEN dt.errors ? 'contact' THEN 'error'::public.import_data_state ELSE 'processing'::public.import_data_state END
            FROM %2$I v
            WHERE dt.row_id = v.row_id;
        $$,
            v_data_table_name,  /* %1$I */
            v_source_view_name  /* %2$I */
        );
        RAISE DEBUG '[Job %] process_contact: Updating state post-merge with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        v_update_count := v_update_count - v_error_count;

        RAISE DEBUG '[Job %] process_contact: Merge finished. Success: %, Errors: %', p_job_id, v_update_count, v_error_count;

    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
        RAISE WARNING '[Job %] process_contact: Error during temporal_merge: %. SQLSTATE: %', p_job_id, error_message, SQLSTATE;
        -- The batch is one subtransaction (admin.import_job_process_batch): re-raised, the error
        -- rolls back every write of the batch and is stored once on the job, with its SQLSTATE and
        -- context, as import_job.error.processing_failed (gwn5mm). Rows get no copy of it.
        RAISE;
    END;

    RAISE DEBUG '[Job %] process_contact (Batch): Finished for step %. Total Processed: %, Errors: %',
        p_job_id, p_step_code, v_update_count + v_error_count, v_error_count;
END;
$procedure$;

CREATE OR REPLACE PROCEDURE import.process_establishment(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    error_message TEXT;
    v_batch_result RECORD;
    rec_created_est RECORD;
    v_select_list TEXT;
    v_job_mode public.import_mode;
    v_start_time TIMESTAMPTZ;
    v_duration_ms NUMERIC;
    v_merge_mode sql_saga.temporal_merge_mode;
    v_listed text[];
    v_payload text;
BEGIN
    v_start_time := clock_timestamp();
    RAISE DEBUG '[Job %] process_establishment (Batch): Starting operation for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    SELECT * INTO v_definition FROM jsonb_populate_record(NULL::public.import_definition, v_job.definition_snapshot->'import_definition');

    IF v_definition IS NULL THEN
        RAISE EXCEPTION '[Job %] Failed to load valid import_definition object from definition_snapshot', p_job_id;
    END IF;

    v_job_mode := v_definition.mode;
    IF v_job_mode IS NULL OR v_job_mode NOT IN ('establishment_formal', 'establishment_informal') THEN
        RAISE EXCEPTION '[Job %] Invalid or missing mode for establishment processing: %. Expected ''establishment_formal'' or ''establishment_informal''.', p_job_id, v_job_mode;
    END IF;
    RAISE DEBUG '[Job %] process_establishment: Job mode is %', p_job_id, v_job_mode;

    -- Find the step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'establishment';
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] establishment target not found in snapshot', p_job_id;
    END IF;

    -- Create an updatable view over the batch data. This view will be the source for the temporal_merge.
    -- The view's columns are conditional on the job mode. This ensures that for 'formal' establishment
    -- imports, we only affect legal_unit_id links, and for 'informal' imports, we only affect
    -- enterprise_id links. This prevents temporal_merge from overwriting existing links with NULLs,
    -- which would violate the check constraint on the 'establishment' table.
    -- The payload is the columns the file gives (import.payload_column_if_file_gives); a column the file does
    -- not give is left out of the source, so the merge leaves it untouched.
    v_listed := import.listed_raw_columns(v_job);
    v_payload := COALESCE(NULLIF(concat_ws(', ',
        import.payload_column_if_file_gives('name', 'establishment_id', ARRAY['name_raw'], v_listed),
        import.payload_column_if_file_gives('birth_date', 'establishment_id', ARRAY['birth_date_raw'], v_listed),
        import.payload_column_if_file_gives('death_date', 'establishment_id', ARRAY['death_date_raw'], v_listed),
        import.payload_column_if_file_gives('sector_id', 'establishment_id', ARRAY['sector_code_raw'], v_listed),
        import.payload_column_if_file_gives('unit_size_id', 'establishment_id', ARRAY['unit_size_code_raw'], v_listed),
        import.payload_column_if_file_gives('status_id', 'establishment_id', ARRAY['status_code_raw'], v_listed),
        import.payload_column_if_file_gives('data_source_id', 'establishment_id', ARRAY['data_source_code_raw'], v_listed)), '') || ',', '');
    IF v_job_mode = 'establishment_formal' THEN
        v_select_list := format($$
            dt.row_id AS data_row_id, dt.founding_row_id,
            %1$s
            dt.valid_from, dt.valid_to, dt.valid_until,
            %2$s
            dt.establishment_id AS id,
            dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
            dt.errors,
            dt.merge_status
        $$,
            COALESCE(NULLIF(concat_ws(', ',
                import.payload_column_if_file_gives('legal_unit_id', 'establishment_id', ARRAY['legal_unit_tax_ident_raw', 'legal_unit_stat_ident_raw'], v_listed),
                import.payload_column_if_file_gives('primary_for_legal_unit', 'establishment_id', ARRAY['legal_unit_tax_ident_raw', 'legal_unit_stat_ident_raw'], v_listed)), '') || ',', '') /* %1$s */,
            v_payload /* %2$s */);
    ELSIF v_job_mode = 'establishment_informal' THEN
        v_select_list := format($$
            dt.row_id AS data_row_id, dt.founding_row_id,
            dt.enterprise_id,
            dt.primary_for_enterprise,
            dt.valid_from, dt.valid_to, dt.valid_until,
            %1$s
            dt.establishment_id AS id,
            dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
            dt.errors,
            dt.merge_status
        $$, v_payload /* %1$s */);
    END IF;

    -- Drop the view if it exists from a previous run in the same session, to avoid column name/type conflicts with CREATE OR REPLACE VIEW.
    IF to_regclass('pg_temp.temp_es_source_view') IS NOT NULL THEN
        DROP VIEW pg_temp.temp_es_source_view;
    END IF;

    v_sql := format($$
        CREATE TEMP VIEW temp_es_source_view AS
        SELECT %1$s
        FROM public.%2$I AS dt
        WHERE dt.batch_seq = %3$L AND dt.action = 'use';
    $$,
        v_select_list,     /* %1$s */
        v_data_table_name, /* %2$I */
        p_batch_seq        /* %3$L */
    );
    RAISE DEBUG '[Job %] process_establishment: Creating temp source view with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;

    BEGIN
        -- Demotion logic
        IF to_regclass('pg_temp.temp_es_demotion_source') IS NOT NULL THEN DROP TABLE temp_es_demotion_source; END IF;
        CREATE TEMP TABLE temp_es_demotion_source (
            row_id int generated by default as identity, id INT NOT NULL, valid_from DATE NOT NULL, valid_until DATE NOT NULL,
            primary_for_legal_unit BOOLEAN, primary_for_enterprise BOOLEAN,
            edit_by_user_id INT, edit_at TIMESTAMPTZ, edit_comment TEXT
        ) ON COMMIT DROP;

        IF v_job_mode = 'establishment_formal' THEN
            v_sql := format($$
                INSERT INTO temp_es_demotion_source (id, valid_from, valid_until, primary_for_legal_unit, edit_by_user_id, edit_at, edit_comment)
                SELECT ex_es.id, ipes.new_primary_valid_from, ipes.new_primary_valid_until, false, ipes.demotion_edit_by_user_id, ipes.demotion_edit_at,
                       'Demoted from primary for LU by import job ' || %1$L || '; new primary is EST ' ||
                       COALESCE(ipes.incoming_est_id::TEXT, 'NEW') || ' for LU ' || ipes.target_legal_unit_id ||
                       ' during [' || ipes.new_primary_valid_from || ', ' || ipes.new_primary_valid_until || ')'
                FROM public.establishment ex_es
                JOIN (SELECT dt.establishment_id AS incoming_est_id, dt.legal_unit_id AS target_legal_unit_id, dt.valid_from AS new_primary_valid_from, dt.valid_until AS new_primary_valid_until, dt.edit_by_user_id AS demotion_edit_by_user_id, dt.edit_at AS demotion_edit_at FROM public.%2$I dt WHERE dt.batch_seq = $1 AND dt.primary_for_legal_unit = true AND dt.legal_unit_id IS NOT NULL) AS ipes
                ON ex_es.legal_unit_id = ipes.target_legal_unit_id
                WHERE ex_es.id IS DISTINCT FROM ipes.incoming_est_id AND ex_es.primary_for_legal_unit = true AND public.from_until_overlaps(ex_es.valid_from, ex_es.valid_until, ipes.new_primary_valid_from, ipes.new_primary_valid_until);
            $$, p_job_id /* %1$L */, v_data_table_name /* %2$I */);
            RAISE DEBUG '[Job %] process_establishment: Populating demotion source (formal) with SQL: %', p_job_id, v_sql;
            EXECUTE v_sql USING p_batch_seq;

            IF FOUND THEN
                CALL sql_saga.temporal_merge(
                    target_table => 'public.establishment'::regclass,
                    source_table => 'temp_es_demotion_source'::regclass,
                    primary_identity_columns => ARRAY['id'],
                    mode => 'PATCH_FOR_PORTION_OF',
                    row_id_column => 'row_id'
                );
                FOR v_batch_result IN SELECT * FROM pg_temp.temporal_merge_feedback WHERE status = 'ERROR' LOOP RAISE WARNING '[Job %] process_establishment: Error during PFLU demotion for EST ID %: %', p_job_id, (v_batch_result.target_entity_ids->0->>'id')::INT, v_batch_result.error_message; END LOOP;
                TRUNCATE TABLE temp_es_demotion_source;
            END IF;
        ELSIF v_job_mode = 'establishment_informal' THEN
            v_sql := format($$
                INSERT INTO temp_es_demotion_source (id, valid_from, valid_until, primary_for_enterprise, edit_by_user_id, edit_at, edit_comment)
                SELECT ex_es.id, ipes.new_primary_valid_from, ipes.new_primary_valid_until, false, ipes.demotion_edit_by_user_id, ipes.demotion_edit_at,
                       'Demoted from primary for EN by import job ' || %1$L || '; new primary is EST ' ||
                       COALESCE(ipes.incoming_est_id::TEXT, 'NEW') || ' for EN ' || ipes.target_enterprise_id ||
                       ' during [' || ipes.new_primary_valid_from || ', ' || ipes.new_primary_valid_until || ')'
                FROM public.establishment ex_es
                JOIN (SELECT dt.establishment_id AS incoming_est_id, dt.enterprise_id AS target_enterprise_id, dt.valid_from AS new_primary_valid_from, dt.valid_until AS new_primary_valid_until, dt.edit_by_user_id AS demotion_edit_by_user_id, dt.edit_at AS demotion_edit_at FROM public.%2$I dt WHERE dt.batch_seq = $1 AND dt.primary_for_enterprise = true AND dt.enterprise_id IS NOT NULL) AS ipes
                ON ex_es.enterprise_id = ipes.target_enterprise_id
                WHERE ex_es.id IS DISTINCT FROM ipes.incoming_est_id AND ex_es.primary_for_enterprise = true AND public.from_until_overlaps(ex_es.valid_from, ex_es.valid_until, ipes.new_primary_valid_from, ipes.new_primary_valid_until);
            $$, p_job_id /* %1$L */, v_data_table_name /* %2$I */);
            RAISE DEBUG '[Job %] process_establishment: Populating demotion source (informal) with SQL: %', p_job_id, v_sql;
            EXECUTE v_sql USING p_batch_seq;

            IF FOUND THEN
                CALL sql_saga.temporal_merge(
                    target_table => 'public.establishment'::regclass,
                    source_table => 'temp_es_demotion_source'::regclass,
                    primary_identity_columns => ARRAY['id'],
                    mode => 'PATCH_FOR_PORTION_OF',
                    row_id_column => 'row_id'
                );
                FOR v_batch_result IN SELECT * FROM pg_temp.temporal_merge_feedback WHERE status = 'ERROR' LOOP RAISE WARNING '[Job %] process_establishment: Error during PFE demotion for EST ID %: %', p_job_id, (v_batch_result.target_entity_ids->0->>'id')::INT, v_batch_result.error_message; END LOOP;
                TRUNCATE TABLE temp_es_demotion_source;
            END IF;
        END IF;

        -- Main data merge operation
        -- dbmsxy 1b: one merge per batch in the job's answer to empty cells (public.import_job.empty_cells):
        -- patch ("Empty keeps") ignores a NULL in the source, upsert ("Empty clears") writes it. The source
        -- carries only the columns the file gives (import.payload_column_if_file_gives), so a column absent from
        -- the file is untouched in both. Strategies that may insert merge the entity; update_only
        -- acts on the portion of time of units that exist.
        v_merge_mode := CASE
            WHEN v_job.strategy = 'update_only' AND v_job.empty_cells = 'upsert' THEN 'UPDATE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.strategy = 'update_only' THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.empty_cells = 'upsert' THEN 'MERGE_ENTITY_UPSERT'::sql_saga.temporal_merge_mode
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- insert_or_update, insert_only
        END;
        RAISE DEBUG '[Job %] process_establishment: Determined merge mode % from strategy %', p_job_id, v_merge_mode, v_job.strategy;

        CALL sql_saga.temporal_merge(
            target_table => 'public.establishment'::regclass,
            source_table => 'temp_es_source_view'::regclass,
            primary_identity_columns => ARRAY['id'],
            mode => v_merge_mode,
            row_id_column => 'data_row_id',
            founding_id_column => 'founding_row_id',
            update_source_with_identity => true,
            update_source_with_feedback => true,
            feedback_status_column => 'merge_status',
            feedback_status_key => 'establishment',
            feedback_error_column => 'errors',
            feedback_error_key => 'establishment'
        );


        -- Process feedback
        v_sql := format($$ SELECT count(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.errors->'establishment' IS NOT NULL $$, v_data_table_name);
        RAISE DEBUG '[Job %] process_establishment: Counting merge errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;

        v_sql := format($$
            UPDATE public.%1$I dt SET
                state = CASE WHEN dt.errors ? 'establishment' THEN 'error'::public.import_data_state ELSE 'processing'::public.import_data_state END
            WHERE dt.batch_seq = $1 AND dt.action = 'use';
        $$, v_data_table_name);
        RAISE DEBUG '[Job %] process_establishment: Updating state post-merge with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        v_update_count := v_update_count - v_error_count;
        RAISE DEBUG '[Job %] process_establishment: temporal_merge finished. Success: %, Errors: %', p_job_id, v_update_count, v_error_count;

        -- Intra-batch propagation of newly assigned establishment_id
        RAISE DEBUG '[Job %] process_establishment: Propagating establishment_id for new entities within the batch.', p_job_id;
        v_sql := format($$
            WITH id_source AS (
                SELECT DISTINCT src.founding_row_id, src.establishment_id
                FROM public.%1$I src
                WHERE src.batch_seq = $1
                  AND src.establishment_id IS NOT NULL
            )
            UPDATE public.%1$I dt
            SET establishment_id = id_source.establishment_id
            FROM id_source
            WHERE dt.batch_seq = $1
              AND dt.founding_row_id = id_source.founding_row_id
              AND dt.establishment_id IS NULL;
        $$, v_data_table_name);
        RAISE DEBUG '[Job %] process_establishment: Propagating establishment_id with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;

        -- Process external identifiers now that establishment_id is available for new units
        CALL import.helper_process_external_idents(p_job_id, p_batch_seq, 'external_idents');

    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
        RAISE WARNING '[Job %] process_establishment: Unhandled error during batch operation: %', p_job_id, replace(error_message, '%', '%%');
        -- The batch is one subtransaction (admin.import_job_process_batch): re-raised, the error
        -- rolls back every write of the batch and is stored once on the job, with its SQLSTATE and
        -- context, as import_job.error.processing_failed (gwn5mm). Rows get no copy of it.
        RAISE;
    END;

    -- The framework now handles advancing priority for all rows.
    -- The source view reads this job's data table; it ends with the batch, not with the job's tables.
    DROP VIEW IF EXISTS pg_temp.temp_es_source_view;
    v_duration_ms := (EXTRACT(EPOCH FROM (clock_timestamp() - v_start_time)) * 1000);
    RAISE DEBUG '[Job %] process_establishment (Batch): Finished in % ms. Success: %, Errors: %', p_job_id, round(v_duration_ms, 2), v_update_count, v_error_count;
END;
$procedure$;

CREATE OR REPLACE PROCEDURE import.process_legal_relationship(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    error_message TEXT;
    v_start_time TIMESTAMPTZ;
    v_duration_ms NUMERIC;
    v_merge_mode sql_saga.temporal_merge_mode;
    v_constraint_name TEXT;
BEGIN
    v_start_time := clock_timestamp();
    RAISE DEBUG '[Job %] process_legal_relationship (Batch): Starting operation for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    SELECT * INTO v_definition FROM jsonb_populate_record(NULL::public.import_definition, v_job.definition_snapshot->'import_definition');
    IF v_definition IS NULL THEN RAISE EXCEPTION '[Job %] Failed to load import_definition from snapshot', p_job_id; END IF;

    SELECT * INTO v_step
    FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list')
    WHERE code = 'legal_relationship';
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] legal_relationship target step not found in snapshot', p_job_id; END IF;

    -- Create updatable view over batch data mapping to legal_relationship columns
    v_sql := format($$
        CREATE OR REPLACE TEMP VIEW temp_legal_relationship_source_view AS
        SELECT
            row_id AS data_row_id,
            founding_row_id,
            legal_relationship_id AS id,
            influencing_id,
            influenced_id,
            type_id,
            percentage,
            valid_from,
            valid_until,
            edit_by_user_id,
            edit_at,
            edit_comment,
            NULLIF(warnings,'{}'::JSONB) AS warnings,
            errors,
            merge_status
        FROM public.%1$I
        WHERE batch_seq = %2$L AND action = 'use';
    $$, v_data_table_name, p_batch_seq);
    EXECUTE v_sql;

    BEGIN
        v_merge_mode := CASE v_job.strategy
            WHEN 'insert_or_update' THEN 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode
            WHEN 'update_only' THEN 'UPDATE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode
        END;
        RAISE DEBUG '[Job %] process_legal_relationship: Determined merge mode % from strategy %', p_job_id, v_merge_mode, v_job.strategy;

        CALL sql_saga.temporal_merge(
            target_table => 'public.legal_relationship'::regclass,
            source_table => 'temp_legal_relationship_source_view'::regclass,
            primary_identity_columns => ARRAY['id'],
            mode => v_merge_mode,
            row_id_column => 'data_row_id',
            founding_id_column => 'founding_row_id',
            update_source_with_identity => true,
            update_source_with_feedback => true,
            feedback_status_column => 'merge_status',
            feedback_status_key => 'legal_relationship',
            feedback_error_column => 'errors',
            feedback_error_key => 'legal_relationship'
        );

        v_sql := format($$ SELECT count(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.errors->'legal_relationship' IS NOT NULL $$, v_data_table_name);
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;

        v_sql := format($$
            UPDATE public.%1$I dt SET
                state = CASE WHEN dt.errors ? 'legal_relationship' THEN 'error'::public.import_data_state ELSE 'processing'::public.import_data_state END
            WHERE dt.batch_seq = $1 AND dt.action = 'use';
        $$, v_data_table_name);
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        v_update_count := v_update_count - v_error_count;

        RAISE DEBUG '[Job %] process_legal_relationship: temporal_merge finished. Success: %, Errors: %', p_job_id, v_update_count, v_error_count;

        -- Propagate newly assigned legal_relationship_id within batch
        v_sql := format($$
            WITH id_source AS (
                SELECT DISTINCT src.founding_row_id, src.legal_relationship_id
                FROM public.%1$I src
                WHERE src.batch_seq = $1
                  AND src.legal_relationship_id IS NOT NULL
            )
            UPDATE public.%1$I dt
            SET legal_relationship_id = id_source.legal_relationship_id
            FROM id_source
            WHERE dt.batch_seq = $1
              AND dt.founding_row_id = id_source.founding_row_id
              AND dt.legal_relationship_id IS NULL;
        $$, v_data_table_name);
        EXECUTE v_sql USING p_batch_seq;

    EXCEPTION WHEN OTHERS THEN
        -- STATBUS-178 BACKSTOP: the DEFERRABLE exclusion legal_relationship_influenced_primary_excl
        -- remains the truth -- analyse's STEP 3b detector is UX, not the guard. If the exclusion
        -- (or any constraint) fires HERE despite the detector, that is a DETECTOR GAP (e.g. a
        -- concurrent writer between analyse and process), and the database message stored on the
        -- job (import_job.error.processing_failed) names the constraint: the gap is recognizable on sight.
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT, v_constraint_name = CONSTRAINT_NAME;
        RAISE WARNING '[Job %] process_legal_relationship: Unhandled error (constraint %): %', p_job_id, COALESCE(NULLIF(v_constraint_name, ''), '-'), replace(error_message, '%', '%%');
        -- The batch is one subtransaction (admin.import_job_process_batch): re-raised, the error
        -- rolls back every write of the batch and is stored once on the job, with its SQLSTATE and
        -- context, as import_job.error.processing_failed (gwn5mm). Rows get no copy of it.
        RAISE;
    END;

    v_duration_ms := (EXTRACT(EPOCH FROM (clock_timestamp() - v_start_time)) * 1000);
    RAISE DEBUG '[Job %] process_legal_relationship (Batch): Finished in % ms. Success: %, Errors: %', p_job_id, round(v_duration_ms, 2), v_update_count, v_error_count;
END;
$procedure$;

CREATE OR REPLACE PROCEDURE import.process_legal_unit(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_definition_snapshot JSONB;
    v_step public.import_step;
    v_edit_by_user_id INT;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    error_message TEXT;
    v_batch_result RECORD;
    rec_created_lu RECORD;
    v_start_time TIMESTAMPTZ;
    v_duration_ms NUMERIC;
    v_merge_mode sql_saga.temporal_merge_mode;
    v_listed text[];
BEGIN
    v_start_time := clock_timestamp();
    RAISE DEBUG '[Job %] process_legal_unit (Batch): Starting operation for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    v_definition_snapshot := v_job.definition_snapshot;

    IF v_definition_snapshot IS NULL OR jsonb_typeof(v_definition_snapshot) != 'object' THEN
        RAISE EXCEPTION '[Job %] Failed to load valid definition snapshot from import_job record', p_job_id;
    END IF;
    SELECT * INTO v_definition FROM jsonb_populate_record(NULL::public.import_definition, v_job.definition_snapshot->'import_definition');
    IF v_definition IS NULL THEN RAISE EXCEPTION '[Job %] Failed to load import_definition from snapshot', p_job_id; END IF;

    -- Find the step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'legal_unit';
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] legal_unit target step not found in snapshot', p_job_id;
    END IF;

    v_edit_by_user_id := v_job.user_id;

    RAISE DEBUG '[Job %] process_legal_unit: Operation Type: %, User ID: %', p_job_id, v_job.strategy, v_edit_by_user_id;

    -- Create an updatable view over the batch data. This avoids copying data to a temp table
    -- and allows sql_saga to write feedback and generated IDs directly back to the main data table.
    -- The payload is the columns the file gives (import.payload_column_if_file_gives); a column the file does
    -- not give is left out of the source, so the merge leaves it untouched.
    v_listed := import.listed_raw_columns(v_job);
    IF to_regclass('pg_temp.temp_lu_source_view') IS NOT NULL THEN DROP VIEW pg_temp.temp_lu_source_view; END IF;
    v_sql := format($$
        CREATE TEMP VIEW temp_lu_source_view AS
        SELECT
            dt.row_id AS data_row_id,
            dt.founding_row_id,
            dt.legal_unit_id AS id,
            %3$s
            dt.valid_from,
            dt.valid_to,
            dt.valid_until,
            dt.enterprise_id,
            dt.primary_for_enterprise,
            dt.edit_by_user_id,
            dt.edit_at,
            dt.edit_comment,
            dt.errors,
            dt.merge_status
        FROM public.%1$I AS dt
        WHERE dt.batch_seq = %2$L AND dt.action = 'use';
    $$, v_data_table_name /* %1$I */, p_batch_seq /* %2$L */,
        COALESCE(NULLIF(concat_ws(', ',
            import.payload_column_if_file_gives('name', 'legal_unit_id', ARRAY['name_raw'], v_listed),
            import.payload_column_if_file_gives('birth_date', 'legal_unit_id', ARRAY['birth_date_raw'], v_listed),
            import.payload_column_if_file_gives('death_date', 'legal_unit_id', ARRAY['death_date_raw'], v_listed),
            import.payload_column_if_file_gives('sector_id', 'legal_unit_id', ARRAY['sector_code_raw'], v_listed),
            import.payload_column_if_file_gives('unit_size_id', 'legal_unit_id', ARRAY['unit_size_code_raw'], v_listed),
            import.payload_column_if_file_gives('status_id', 'legal_unit_id', ARRAY['status_code_raw'], v_listed),
            import.payload_column_if_file_gives('legal_form_id', 'legal_unit_id', ARRAY['legal_form_code_raw'], v_listed),
            import.payload_column_if_file_gives('data_source_id', 'legal_unit_id', ARRAY['data_source_code_raw'], v_listed)), '') || ',', '') /* %3$s */);
    RAISE DEBUG '[Job %] process_legal_unit: Creating temp view with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Log the contents of the source view for debugging
    IF current_setting('client_min_messages') = 'debug' THEN
        DECLARE
            r RECORD;
        BEGIN
            FOR r IN SELECT * FROM temp_lu_source_view ORDER BY data_row_id LOOP
                RAISE DEBUG '[Job %][Row %] process_legal_unit source_view: lu_id=%, ent_id=%, valid_to="%", valid_until="%", death_date="%"', p_job_id, r.data_row_id, r.id, r.enterprise_id, r.valid_to, r.valid_until, r.death_date;
            END LOOP;
        END;
    END IF;

    BEGIN
        -- Demotion logic
        IF to_regclass('pg_temp.temp_lu_demotion_source') IS NOT NULL THEN DROP TABLE temp_lu_demotion_source; END IF;
        CREATE TEMP TABLE temp_lu_demotion_source (
            row_id int generated by default as identity,
            id INT NOT NULL,
            primary_for_enterprise BOOLEAN NOT NULL,
            valid_from DATE NOT NULL,
            valid_until DATE NOT NULL,
            edit_by_user_id INT,
            edit_at TIMESTAMPTZ,
            edit_comment TEXT
        ) ON COMMIT DROP;

        RAISE DEBUG '[Job %] process_legal_unit: Starting demotion of conflicting primary LUs.', p_job_id;
        v_sql := format($$
            INSERT INTO temp_lu_demotion_source (id, primary_for_enterprise, valid_from, valid_until, edit_by_user_id, edit_at, edit_comment)
            SELECT
                ex_lu.id, false, incoming_primary.new_primary_valid_from, incoming_primary.new_primary_valid_until,
                incoming_primary.demotion_edit_by_user_id, incoming_primary.demotion_edit_at,
                'Demoted from primary by import job ' || %1$L ||
                '; new primary is LU ' || COALESCE(incoming_primary.incoming_lu_id::TEXT, 'NEW') ||
                ' for enterprise ' || incoming_primary.target_enterprise_id ||
                ' during [' || incoming_primary.new_primary_valid_from || ', ' || incoming_primary.new_primary_valid_until || ')'
            FROM public.legal_unit ex_lu
            JOIN (
                SELECT dt.legal_unit_id AS incoming_lu_id, dt.enterprise_id AS target_enterprise_id,
                       dt.valid_from AS new_primary_valid_from, dt.valid_until AS new_primary_valid_until,
                       dt.edit_by_user_id AS demotion_edit_by_user_id, dt.edit_at AS demotion_edit_at
                FROM public.%2$I dt
                WHERE dt.batch_seq = $1
                  AND dt.primary_for_enterprise = true AND dt.enterprise_id IS NOT NULL
            ) AS incoming_primary
            ON ex_lu.enterprise_id = incoming_primary.target_enterprise_id
            WHERE ex_lu.id IS DISTINCT FROM incoming_primary.incoming_lu_id
              AND ex_lu.primary_for_enterprise = true
              AND public.from_until_overlaps(ex_lu.valid_from, ex_lu.valid_until, incoming_primary.new_primary_valid_from, incoming_primary.new_primary_valid_until);
        $$, p_job_id /* %1$L */, v_data_table_name /* %2$I */);
        RAISE DEBUG '[Job %] process_legal_unit: Populating demotion source with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;

        IF FOUND THEN
            RAISE DEBUG '[Job %] process_legal_unit: Identified % LUs for demotion.', p_job_id, (SELECT count(*) FROM temp_lu_demotion_source);
            CALL sql_saga.temporal_merge(
                target_table => 'public.legal_unit'::regclass,
                source_table => 'temp_lu_demotion_source'::regclass,
                primary_identity_columns => ARRAY['id'],
                mode => 'PATCH_FOR_PORTION_OF',
                row_id_column => 'row_id'
            );
            FOR v_batch_result IN SELECT * FROM pg_temp.temporal_merge_feedback WHERE status = 'ERROR' LOOP
                 RAISE WARNING '[Job %] process_legal_unit: Error during demotion for LU ID %: %', p_job_id, (v_batch_result.target_entity_ids->0->>'id')::INT, v_batch_result.error_message;
            END LOOP;
        ELSE
            RAISE DEBUG '[Job %] process_legal_unit: No existing primary LUs found to demote.', p_job_id;
        END IF;

        -- Main data merge operation
        -- dbmsxy 1b: one merge per batch in the job's answer to empty cells (public.import_job.empty_cells):
        -- patch ("Empty keeps") ignores a NULL in the source, upsert ("Empty clears") writes it. The source
        -- carries only the columns the file gives (import.payload_column_if_file_gives), so a column absent from
        -- the file is untouched in both. Strategies that may insert merge the entity; update_only
        -- acts on the portion of time of units that exist.
        v_merge_mode := CASE
            WHEN v_job.strategy = 'update_only' AND v_job.empty_cells = 'upsert' THEN 'UPDATE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.strategy = 'update_only' THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.empty_cells = 'upsert' THEN 'MERGE_ENTITY_UPSERT'::sql_saga.temporal_merge_mode
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- insert_or_update, insert_only
        END;
        RAISE DEBUG '[Job %] process_legal_unit: Determined merge mode % from strategy %', p_job_id, v_merge_mode, v_job.strategy;

        RAISE DEBUG '[Job %] process_legal_unit: Calling main sql_saga.temporal_merge operation.', p_job_id;
        CALL sql_saga.temporal_merge(
            target_table => 'public.legal_unit'::regclass,
            source_table => 'temp_lu_source_view'::regclass,
            primary_identity_columns => ARRAY['id'],
            mode => v_merge_mode,
            row_id_column => 'data_row_id',
            founding_id_column => 'founding_row_id',
            update_source_with_identity => true,
            update_source_with_feedback => true,
            feedback_status_column => 'merge_status',
            feedback_status_key => 'legal_unit',
            feedback_error_column => 'errors',
            feedback_error_key => 'legal_unit'
        );


        -- With feedback written directly to the data table, we just need to count successes and errors.
        v_sql := format($$ SELECT count(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.errors->'legal_unit' IS NOT NULL $$, v_data_table_name);
        RAISE DEBUG '[Job %] process_legal_unit: Counting merge errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;

        v_sql := format($$
            UPDATE public.%1$I dt SET
                state = CASE WHEN dt.errors ? 'legal_unit' THEN 'error'::public.import_data_state ELSE 'processing'::public.import_data_state END
            WHERE dt.batch_seq = $1 AND dt.action = 'use';
        $$, v_data_table_name);
        RAISE DEBUG '[Job %] process_legal_unit: Updating state post-merge with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        v_update_count := v_update_count - v_error_count;

        RAISE DEBUG '[Job %] process_legal_unit: temporal_merge finished. Success: %, Errors: %', p_job_id, v_update_count, v_error_count;

        -- Intra-batch propagation of newly assigned legal_unit_id
        RAISE DEBUG '[Job %] process_legal_unit: Propagating legal_unit_id for new entities within the batch.', p_job_id;
        v_sql := format($$
            WITH id_source AS (
                SELECT DISTINCT src.founding_row_id, src.legal_unit_id
                FROM public.%1$I src
                WHERE src.batch_seq = $1
                  AND src.legal_unit_id IS NOT NULL
            )
            UPDATE public.%1$I dt
            SET legal_unit_id = id_source.legal_unit_id
            FROM id_source
            WHERE dt.batch_seq = $1
              AND dt.founding_row_id = id_source.founding_row_id
              AND dt.legal_unit_id IS NULL;
        $$, v_data_table_name);
        RAISE DEBUG '[Job %] process_legal_unit: Propagating legal_unit_id with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;

        -- Process external identifiers now that legal_unit_id is available for new units
        CALL import.helper_process_external_idents(p_job_id, p_batch_seq, 'external_idents');

    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
        RAISE WARNING '[Job %] process_legal_unit: Unhandled error during batch operation: %', p_job_id, replace(error_message, '%', '%%');
        -- The batch is one subtransaction (admin.import_job_process_batch): re-raised, the error
        -- rolls back every write of the batch and is stored once on the job, with its SQLSTATE and
        -- context, as import_job.error.processing_failed (gwn5mm). Rows get no copy of it.
        RAISE;
    END;

    -- The framework now handles advancing priority for all rows, including 'skip'. No update needed here.

    -- The source view reads this job's data table; it ends with the batch, not with the job's tables.
    DROP VIEW IF EXISTS pg_temp.temp_lu_source_view;

    v_duration_ms := (EXTRACT(EPOCH FROM (clock_timestamp() - v_start_time)) * 1000);
    RAISE DEBUG '[Job %] process_legal_unit (Batch): Finished in % ms. Success: %, Errors: %',
        p_job_id, round(v_duration_ms, 2), v_update_count, v_error_count;
END;
$procedure$;

CREATE OR REPLACE PROCEDURE import.process_tags(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_update_count_lu INT := 0;
    v_update_count_est INT := 0;
    v_job_mode public.import_mode;
    error_message TEXT;
    v_select_lu_id_expr TEXT;
    v_select_est_id_expr TEXT;
    v_relevant_rows_count INT;
BEGIN
    RAISE DEBUG '[Job %] process_tags (Batch): Starting operation for batch_seq %', p_job_id, p_batch_seq;

    -- Get job details
    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    SELECT * INTO v_definition FROM jsonb_populate_record(NULL::public.import_definition, v_job.definition_snapshot->'import_definition');
    IF v_definition IS NULL THEN RAISE EXCEPTION '[Job %] Failed to load import_definition from snapshot', p_job_id; END IF;
    v_job_mode := v_definition.mode;

    -- Select the correct parent unit ID column based on job mode, or NULL if not applicable.
    IF v_job_mode = 'legal_unit' THEN
        v_select_lu_id_expr := 'dt.legal_unit_id';
        v_select_est_id_expr := 'NULL::INTEGER';
    ELSIF v_job_mode = 'establishment_formal' THEN
        v_select_lu_id_expr := 'dt.legal_unit_id';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSIF v_job_mode = 'establishment_informal' THEN
        v_select_lu_id_expr := 'NULL::INTEGER';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSE
        RAISE EXCEPTION '[Job %] process_tags: Unhandled job mode % for unit ID selection.', p_job_id, v_job_mode;
    END IF;

    -- Check for relevant rows before proceeding
    v_sql := format($$
        SELECT count(*)
        FROM public.%1$I dt
        WHERE dt.batch_seq = $1
          AND dt.action = 'use' AND dt.tag_id IS NOT NULL;
    $$, v_data_table_name);
    RAISE DEBUG '[Job %] process_tags: Checking for relevant rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql
    INTO v_relevant_rows_count USING p_batch_seq;

    IF v_relevant_rows_count = 0 THEN
        RAISE DEBUG '[Job %] process_tags: No usable tag data in this batch for step %. Skipping.', p_job_id, p_step_code;
        RETURN;
    END IF;

    -- Create a temp table with only the necessary data for the batch
    IF to_regclass('pg_temp.temp_tags_for_batch') IS NOT NULL THEN DROP TABLE temp_tags_for_batch; END IF;
    CREATE TEMP TABLE temp_tags_for_batch (
        row_id INTEGER PRIMARY KEY,
        tag_id INT NOT NULL,
        legal_unit_id INT,
        establishment_id INT,
        edit_by_user_id INT,
        edit_at TIMESTAMPTZ,
        edit_comment TEXT
    ) ON COMMIT DROP;

    v_sql := format($$
        INSERT INTO temp_tags_for_batch (row_id, tag_id, legal_unit_id, establishment_id, edit_by_user_id, edit_at, edit_comment)
        SELECT
            dt.row_id,
            dt.tag_id,
            %2$s,
            %3$s,
            dt.edit_by_user_id,
            dt.edit_at,
            dt.edit_comment
        FROM public.%1$I dt
        WHERE dt.batch_seq = $1
          AND dt.action = 'use'
          AND dt.tag_id IS NOT NULL;
    $$,
        v_data_table_name,    /* %1$I */
        v_select_lu_id_expr,  /* %2$s */
        v_select_est_id_expr  /* %3$s */
    );

    RAISE DEBUG '[Job %] process_tags: Populating temp source table: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;

    -- Use two separate MERGE statements due to partial unique indexes on tag_for_unit
    BEGIN
        -- Merge for Legal Units
        MERGE INTO public.tag_for_unit AS t
        USING (SELECT * FROM temp_tags_for_batch WHERE legal_unit_id IS NOT NULL) AS s
        ON (t.tag_id = s.tag_id AND t.legal_unit_id = s.legal_unit_id)
        WHEN MATCHED AND t.edit_at < s.edit_at THEN
            UPDATE SET
                edit_by_user_id = s.edit_by_user_id,
                edit_at = s.edit_at,
                edit_comment = s.edit_comment
        WHEN NOT MATCHED THEN
            INSERT (tag_id, legal_unit_id, edit_by_user_id, edit_at, edit_comment)
            VALUES (s.tag_id, s.legal_unit_id, s.edit_by_user_id, s.edit_at, s.edit_comment);
        GET DIAGNOSTICS v_update_count_lu = ROW_COUNT;

        -- Merge for Establishments
        MERGE INTO public.tag_for_unit AS t
        USING (SELECT * FROM temp_tags_for_batch WHERE establishment_id IS NOT NULL) AS s
        ON (t.tag_id = s.tag_id AND t.establishment_id = s.establishment_id)
        WHEN MATCHED AND t.edit_at < s.edit_at THEN
            UPDATE SET
                edit_by_user_id = s.edit_by_user_id,
                edit_at = s.edit_at,
                edit_comment = s.edit_comment
        WHEN NOT MATCHED THEN
            INSERT (tag_id, establishment_id, edit_by_user_id, edit_at, edit_comment)
            VALUES (s.tag_id, s.establishment_id, s.edit_by_user_id, s.edit_at, s.edit_comment);
        GET DIAGNOSTICS v_update_count_est = ROW_COUNT;

        RAISE DEBUG '[Job %] process_tags: Merged % LU links and % EST links.', p_job_id, v_update_count_lu, v_update_count_est;

        -- Update _data table with the resulting tag_for_unit_id
        v_sql := format($$
            UPDATE public.%1$I dt SET
                tag_for_unit_id = tfu.id,
                state = 'processing'
            FROM temp_tags_for_batch t
            JOIN public.tag_for_unit tfu
                ON tfu.tag_id = t.tag_id
               AND tfu.legal_unit_id IS NOT DISTINCT FROM t.legal_unit_id
               AND tfu.establishment_id IS NOT DISTINCT FROM t.establishment_id
            WHERE dt.row_id = t.row_id;
        $$, v_data_table_name);
        RAISE DEBUG '[Job %] process_tags: Updating data table with tag_for_unit_id with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;

    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
        RAISE WARNING '[Job %] process_tags: Error during batch operation: %. SQLSTATE: %', p_job_id, error_message, SQLSTATE;
        -- The batch is one subtransaction (admin.import_job_process_batch): re-raised, the error
        -- rolls back every write of the batch and is stored once on the job, with its SQLSTATE and
        -- context, as import_job.error.processing_failed (gwn5mm). Rows get no copy of it.
        RAISE;
    END;

    RAISE DEBUG '[Job %] process_tags (Batch): Finished for step %. Total Processed: %',
        p_job_id, p_step_code, v_update_count_lu + v_update_count_est;
END;
$procedure$;

COMMENT ON COLUMN public.import_job.error IS
'Why the job failed, as jsonb text keyed by what failed. This is the one place a processing failure is stored, and the rows carry no copy of it. A processing failure is {"processing_failed": {step, batch_seq, batch_count, first_row_id, last_row_id, imported_rows, message, sqlstate, detail, context}}: the step and batch it stopped in, the batch''s rows, the rows the batches before it imported (they stay imported), and what the database said. It is stored here only; the rows of the batch get no copy and the data page marks them from it (gwn5mm).';


COMMENT ON PROCEDURE admin.import_job_process_batch(import_job, integer) IS
'Runs one processing batch through every step the job runs. Each batch commits on its own, for speed: a failing step raises (SQLSTATE SB001, the failure as jsonb in DETAIL), admin.import_job_processing_phase undoes only this batch, and the batches before it stay imported. A processing failure is a StatBus fault, so analysis must find every row error before processing starts (gwn5mm).';
COMMENT ON FUNCTION admin.import_job_processing_phase(import_job) IS
'Processes the next batch, then the holistic steps. Batches commit one by one, for speed: when a batch fails, only that batch is undone, the batches before it stay imported (a partial import, by design), and the failure is stored once as import_job.error.processing_failed. Because processing does not stop to judge rows, analysis must find every error first. The rows of the failing batch and later batches keep ''processing'' and their batch_seq on purpose: they are not reset to analysed, so the affected batch stays visible (gwn5mm).';

END;
