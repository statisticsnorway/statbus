-- Migration 20261201231003: an import job runs only the steps its file uses, and records why (dbmsxy checks 5-6).
-- Each import step declares whether it runs for every row or only when the file has its columns
-- (import_step.runs, with its reason in import_step.runs_reason). When the job states its header,
-- admin.import_job_state_file_columns records each step of the job in public.import_job_step,
-- and the analysis and processing phases run only the steps recorded as running.
-- Also: a job dated by its time frame names the frame and its dates in its columns' reasons
-- (import.file_column_uses).
BEGIN;

CREATE TYPE public.import_step_runs AS ENUM ('always', 'when_file_has_its_columns');
COMMENT ON TYPE public.import_step_runs IS
'When an import step runs for a job. always: every row needs it whatever the file carries, because it identifies, dates, links, creates or stamps the unit. when_file_has_its_columns: it only attaches values the file gives (a location, an activity, a contact, statistical variables, tags), so a file without its columns leaves it nothing to do, and skipping it saves the analysis time.';

ALTER TABLE public.import_step
    ADD COLUMN runs public.import_step_runs NOT NULL DEFAULT 'always',
    ADD COLUMN runs_reason text;
COMMENT ON COLUMN public.import_step.runs IS
'When the step runs for a job (public.import_step_runs); read when the job states its file''s header to fill public.import_job_step.';
COMMENT ON COLUMN public.import_step.runs_reason IS
'For a step that always runs: why every row needs it, in plain words shown to the person as the job''s reason for running it.';

UPDATE public.import_step SET runs = 'when_file_has_its_columns'
 WHERE code IN ('physical_location', 'postal_location', 'primary_activity', 'secondary_activity',
                'contact', 'statistical_variables', 'tags');
UPDATE public.import_step AS s SET runs_reason = r.reason
  FROM (VALUES
    ('valid_time', 'Dates each row'),
    ('length_limits', 'Checks the length of each value'),
    ('date_consistency', 'Checks each row''s dates against the unit''s life'),
    ('external_idents', 'Identifies the unit'),
    ('data_source', 'Records where the data comes from'),
    ('status', 'Gives the unit its status'),
    ('enterprise_link_for_legal_unit', 'Links the unit to its enterprise'),
    ('enterprise_link_for_establishment', 'Links the unit to its enterprise'),
    ('link_establishment_to_legal_unit', 'Links the establishment to its legal unit'),
    ('legal_relationship', 'Relates the legal units'),
    ('legal_unit', 'Writes the unit'),
    ('establishment', 'Writes the unit'),
    ('power_group_link', 'Links the unit to its power group'),
    ('edit_info', 'Stamps the edit'),
    ('metadata', 'Keeps each row''s state')
  ) AS r(code, reason)
 WHERE s.code = r.code;
ALTER TABLE public.import_step
    ADD CONSTRAINT runs_reason_when_always CHECK ((runs = 'always') = (runs_reason IS NOT NULL));

CREATE TABLE public.import_job_step (
    job_id integer NOT NULL REFERENCES public.import_job(id) ON DELETE CASCADE,
    step_id integer NOT NULL REFERENCES public.import_step(id) ON DELETE CASCADE,
    runs boolean NOT NULL,
    reason text NOT NULL CHECK (reason <> ''),
    PRIMARY KEY (job_id, step_id)
);
COMMENT ON TABLE public.import_job_step IS
'Each import step of a job, whether it runs for the job''s file, and why. Filled when the job states its header (admin.import_job_state_file_columns), from import_step.runs and the file''s used columns (public.import_job_column); the analysis and processing phases run only the steps that run (import.job_steps_that_run), so a file of a few columns is not analysed for the columns it lacks.';
COMMENT ON COLUMN public.import_job_step.job_id IS 'The import job.';
COMMENT ON COLUMN public.import_job_step.step_id IS 'An import step of the job''s definition (its snapshot''s import_step_list).';
COMMENT ON COLUMN public.import_job_step.runs IS 'Whether the job runs the step.';
COMMENT ON COLUMN public.import_job_step.reason IS 'Why the step runs or not, in plain words shown to the person: the step''s import_step.runs_reason, the file columns it reads, or that the file has none of its columns.';

ALTER TABLE public.import_job_step ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.import_job_step TO authenticated;
CREATE POLICY import_job_step_authenticated_select_all ON public.import_job_step
    FOR SELECT TO authenticated USING (true);

-- Jobs that stated their header before steps were chosen by the file run every step, as they did.
INSERT INTO public.import_job_step (job_id, step_id, runs, reason)
SELECT j.id, (st->>'id')::integer, true, 'Job from before steps were chosen by the file'
  FROM public.import_job AS j
 CROSS JOIN LATERAL jsonb_array_elements(COALESCE(j.definition_snapshot->'import_step_list', '[]'::jsonb)) AS st
  JOIN public.import_step AS s ON s.id = (st->>'id')::integer;

CREATE FUNCTION import.job_step_runs(p_job_id integer)
RETURNS TABLE (step_id integer, runs boolean, reason text)
LANGUAGE sql STABLE
AS $job_step_runs$
    -- Each step of the job's snapshot. A step that always runs gives its own reason; another runs
    -- when a used file column (import_job_column.use = 'used') fills one of its data columns.
    WITH job AS (
        SELECT j.definition_snapshot FROM public.import_job AS j WHERE j.id = p_job_id
    ), step AS (
        SELECT (st->>'id')::integer AS id, (st->>'priority')::integer AS priority, s.runs, s.runs_reason
          FROM job CROSS JOIN LATERAL jsonb_array_elements(job.definition_snapshot->'import_step_list') AS st
          JOIN public.import_step AS s ON s.id = (st->>'id')::integer
    ), carried AS (
        SELECT (dc->>'step_id')::integer AS step_id, string_agg(jc.column_name, ', ' ORDER BY jc.ordinal) AS columns
          FROM job CROSS JOIN LATERAL jsonb_array_elements(job.definition_snapshot->'import_data_column_list') AS dc
          JOIN public.import_job_column AS jc
            ON jc.job_id = p_job_id AND jc.use = 'used' AND jc.data_column = dc->>'column_name'
         GROUP BY 1
    )
    SELECT step.id,
           step.runs = 'always' OR carried.columns IS NOT NULL,
           CASE WHEN step.runs = 'always' THEN step.runs_reason
                WHEN carried.columns IS NOT NULL THEN 'The file has ' || carried.columns
                ELSE 'The file has none of its columns' END
      FROM step LEFT JOIN carried ON carried.step_id = step.id
     ORDER BY step.priority, step.id;
$job_step_runs$;
COMMENT ON FUNCTION import.job_step_runs(integer) IS
'Whether each step of a job runs for its file, and why, from import_step.runs and the job''s used columns; stored in public.import_job_step when the header is stated.';

CREATE FUNCTION import.job_steps_that_run(job public.import_job)
RETURNS jsonb
LANGUAGE sql STABLE
AS $job_steps_that_run$
    -- Kept in the snapshot's order, which settles steps of equal priority.
    SELECT COALESCE(jsonb_agg(st ORDER BY st_order), '[]'::jsonb)
      FROM jsonb_array_elements(job.definition_snapshot->'import_step_list') WITH ORDINALITY AS l(st, st_order)
     WHERE EXISTS (SELECT 1 FROM public.import_job_step AS js
                    WHERE js.job_id = job.id AND js.step_id = (st->>'id')::integer AND js.runs);
$job_steps_that_run$;
COMMENT ON FUNCTION import.job_steps_that_run(public.import_job) IS
'The job''s snapshot steps (import_step_list) that run for its file (public.import_job_step.runs): the step list the analysis and processing phases follow.';

CREATE OR REPLACE FUNCTION admin.import_job_state_file_columns(p_job_id integer, p_column_names text[])
 RETURNS SETOF import_job_column
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'admin', 'pg_temp'
AS $function$
DECLARE
    v_job public.import_job;
    v_role text;
    v_repeated text[];
    v_inserting boolean;
    v_missing text[];
    v_col text;
    v_upload_changed boolean := false;
BEGIN
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_job_id;
    END IF;
    -- The caller must be allowed to change this job: the job owner or an admin.
    -- Inside SECURITY DEFINER current_user is the owner, so the caller's role
    -- is read from the role setting (SET ROLE by PostgREST or test.set_user_from_email);
    -- 'none' means no SET ROLE, i.e. a direct superuser session such as a migration.
    v_role := current_setting('role', true);
    IF NOT (
        (v_role = 'none' AND (SELECT rolsuper FROM pg_roles WHERE rolname = session_user))
        OR (v_role <> 'none' AND pg_has_role(v_role::name, 'admin_user', 'MEMBER'))
        OR v_job.user_id = (SELECT u.id FROM auth.user AS u WHERE u.email = v_role)
    ) THEN
        RAISE EXCEPTION 'Not allowed to change import job %', p_job_id USING ERRCODE = 'insufficient_privilege';
    END IF;

    -- The header is the file's until its rows arrive; a header stated again before then replaces it.
    IF v_job.state <> 'waiting_for_upload' THEN
        RAISE EXCEPTION 'The columns of import job % (%) cannot change: its file has been uploaded', p_job_id, v_job.slug
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;

    SELECT array_agg(DISTINCT trim(c) ORDER BY trim(c)) INTO v_repeated
      FROM unnest(p_column_names) AS c
     WHERE trim(c) <> ''
     GROUP BY trim(c) HAVING count(*) > 1;
    IF v_repeated IS NOT NULL THEN
        RAISE EXCEPTION 'The file''s header names % more than once', array_to_string(v_repeated, ', ')
            USING ERRCODE = 'check_violation';
    END IF;

    -- What the definition's strategy requires of a file, per step (import_data_column.file_requires):
    -- a step is missing when the header has none of the source columns that meet it.
    v_inserting := (v_job.definition_snapshot->'import_definition'->>'strategy') IN ('insert_only', 'insert_or_update', 'insert_or_replace');
    WITH required AS (
        SELECT (item.target_data_column->>'step_id')::integer AS step_id,
               item.target_data_column->>'file_requires' AS file_requires,
               item.source_column->>'column_name' AS source_column,
               (item.source_column->>'priority')::integer AS source_priority
          FROM jsonb_to_recordset(COALESCE(v_job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
               AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
         WHERE item.source_column IS NOT NULL
           AND item.target_data_column->>'purpose' = 'source_input'
           AND (item.target_data_column->>'file_requires' = 'one_of_step'
                OR (v_inserting AND item.target_data_column->>'file_requires' = 'one_of_step_when_inserting'))
    ), missing AS (
        SELECT r.step_id, r.file_requires, array_agg(r.source_column ORDER BY r.source_priority) AS columns
          FROM required AS r
         GROUP BY r.step_id, r.file_requires
        HAVING NOT bool_or(r.source_column = ANY (SELECT trim(c) FROM unnest(p_column_names) AS c))
    )
    SELECT array_agg(
               CASE WHEN cardinality(m.columns) = 1 THEN m.columns[1] ELSE 'one of ' || array_to_string(m.columns, ', ') END
               || CASE m.file_requires WHEN 'one_of_step' THEN ' (to name each unit)'
                                       ELSE ' (a new unit gets it no other way)' END
               ORDER BY m.file_requires, m.step_id)
      INTO v_missing
      FROM missing AS m;
    IF v_missing IS NOT NULL THEN
        RAISE EXCEPTION 'This file cannot be imported with %: it needs %.',
                v_job.definition_snapshot->'import_definition'->>'name', array_to_string(v_missing, '; ')
            USING ERRCODE = 'check_violation',
                  HINT = CASE WHEN v_inserting
                              THEN 'Add the columns to the file, or, to change only units that exist, import it with a definition that only updates (strategy update_only).'
                              ELSE 'Add the columns to the file.' END;
    END IF;

    DELETE FROM public.import_job_column WHERE job_id = p_job_id;
    INSERT INTO public.import_job_column (job_id, ordinal, column_name, use, data_column, reason)
    SELECT p_job_id, u.ordinal, u.column_name, u.use, u.data_column, u.reason
      FROM import.file_column_uses(job => v_job, column_names => p_column_names) AS u;

    -- Which steps run for this file, and why (public.import_job_step).
    DELETE FROM public.import_job_step WHERE job_id = p_job_id;
    INSERT INTO public.import_job_step (job_id, step_id, runs, reason)
    SELECT p_job_id, s.step_id, s.runs, s.reason FROM import.job_step_runs(p_job_id) AS s;

    -- The upload table is the file as it is: it has the definition's source columns, and a column for
    -- each other column of the header. One added for a header stated before, and not in this one, goes.
    -- row_id is the table's own line number (admin.import_job_generate), not a file column.
    FOR v_col IN
        SELECT a.attname::text
          FROM pg_catalog.pg_attribute AS a
         WHERE a.attrelid = format('public.%I', v_job.upload_table_name)::regclass
           AND a.attnum > 0 AND NOT a.attisdropped AND a.attname <> 'row_id'
           AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_job.definition_snapshot->'import_source_column_list') AS sc
                            WHERE sc->>'column_name' = a.attname)
           AND NOT EXISTS (SELECT 1 FROM public.import_job_column AS jc
                            WHERE jc.job_id = p_job_id AND jc.column_name = a.attname)
         ORDER BY a.attnum
    LOOP
        EXECUTE format('ALTER TABLE public.%I DROP COLUMN %I', v_job.upload_table_name, v_col);
        v_upload_changed := true;
    END LOOP;
    FOR v_col IN
        SELECT jc.column_name
          FROM public.import_job_column AS jc
         WHERE jc.job_id = p_job_id
           AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute AS a
                            WHERE a.attrelid = format('public.%I', v_job.upload_table_name)::regclass
                              AND a.attname = jc.column_name AND a.attnum > 0 AND NOT a.attisdropped)
         ORDER BY jc.ordinal
    LOOP
        EXECUTE format('ALTER TABLE public.%I ADD COLUMN %I TEXT', v_job.upload_table_name, v_col);
        v_upload_changed := true;
    END LOOP;
    IF v_upload_changed THEN
        NOTIFY pgrst, 'reload schema';
    END IF;

    RETURN QUERY SELECT * FROM public.import_job_column WHERE job_id = p_job_id ORDER BY ordinal;
END;
$function$
;

CREATE OR REPLACE FUNCTION admin.import_job_analysis_phase(job import_job)
 RETURNS boolean
 LANGUAGE plpgsql
AS $function$
/*
RATIONALE for State Management and Control Flow:

This function manages the analysis phase of an import job. Its logic is designed
to be robust and provide clear progress feedback, especially for long-running steps.

The process is strictly separated into two stages across different transactions,
driven by the worker's rescheduling mechanism:

1.  **Discovery & State Update Transaction**:
    - The function scans for the next step with pending work.
    - If found, its *only* action is to UPDATE `import_job.current_step_code` and
      return TRUE.
    - This commits the state change in a very fast transaction, making the UI
      immediately aware of which step is *about to* be processed. The orchestrator
      then reschedules the job.

2.  **Work Execution Transaction**:
    - On the next worker run, `job.current_step_code` is now set.
    - The function enters "execution mode" and processes one unit of work for that
      step (one batch for batched steps, or all rows for holistic steps).
    - If the step completes (no more rows to process), it clears `current_step_code`
      and returns TRUE, again triggering a reschedule to return to discovery mode.

This two-stage approach prevents a long-running step from blocking its own status
update, ensuring the system's state is always accurate and transparent.
*/
DECLARE
    v_steps JSONB;
    v_step_rec RECORD;
    v_proc_to_call REGPROC;
    v_current_batch INTEGER;
    v_error_message TEXT;
    v_rows_exist BOOLEAN;
    v_rows_processed INT;
    v_current_phase_data_state public.import_data_state := 'analysing'::public.import_data_state;
BEGIN
    RAISE DEBUG '[Job %] ----- import_job_analysis_phase START (current step: %) -----', job.id, COALESCE(job.current_step_code, 'none');

    -- Only the steps this job runs (public.import_job_step.runs, set from the file's used columns).
    v_steps := import.job_steps_that_run(job);
    IF v_steps IS NULL OR jsonb_typeof(v_steps) != 'array' THEN
        RAISE EXCEPTION '[Job %] Failed to load valid import_step_list array from definition_snapshot', job.id;
    END IF;

    -- STAGE 1: EXECUTION MODE
    -- If a step is already selected, execute a unit of work for it.
    IF job.current_step_code IS NOT NULL THEN
        SELECT * INTO v_step_rec
        FROM jsonb_populate_recordset(NULL::public.import_step, v_steps)
        WHERE code = job.current_step_code;

        IF NOT FOUND THEN
             RAISE EXCEPTION '[Job %] Could not find current step % in job definition snapshot.', job.id, job.current_step_code;
        END IF;

        v_proc_to_call := v_step_rec.analyse_procedure;
        v_rows_processed := 0;

        IF v_proc_to_call IS NOT NULL THEN
            BEGIN
                IF COALESCE(v_step_rec.is_holistic, false) THEN
                    -- HOLISTIC: check for work and run once.
                    EXECUTE format($$SELECT EXISTS(SELECT 1 FROM public.%I WHERE state IN (%L, 'error') AND last_completed_priority < %L LIMIT 1)$$,
                        job.data_table_name, v_current_phase_data_state, v_step_rec.priority)
                    INTO v_rows_exist;

                    IF v_rows_exist THEN
                        RAISE DEBUG '[Job %] Executing HOLISTIC step % (priority %)', job.id, v_step_rec.code, v_step_rec.priority;
                        EXECUTE format('CALL %s($1, $2, $3)', v_proc_to_call::text) USING job.id, NULL::INTEGER, v_step_rec.code;
                        v_rows_processed := 1; -- Mark as having done work.
                    END IF;
                ELSE
                    -- BATCHED: find and process one batch.
                    EXECUTE format(
                        $$SELECT MIN(batch_seq) FROM public.%1$I WHERE state IN (%2$L, 'error') AND last_completed_priority < %3$L$$,
                        job.data_table_name,        /* %1$I */
                        v_current_phase_data_state, /* %2$L */
                        v_step_rec.priority         /* %3$L */
                    ) INTO v_current_batch;

                    IF v_current_batch IS NOT NULL THEN
                        RAISE DEBUG '[Job %] Executing BATCHED step % (priority %), found batch_seq: %.', job.id, v_step_rec.code, v_step_rec.priority, v_current_batch;
                        EXECUTE format('CALL %s($1, $2, $3)', v_proc_to_call::text) USING job.id, v_current_batch, v_step_rec.code;
                        EXECUTE format($$SELECT COUNT(*) FROM public.%I WHERE batch_seq = %L$$, job.data_table_name, v_current_batch) INTO v_rows_processed;
                    END IF;
                END IF;
            EXCEPTION WHEN OTHERS THEN
                GET STACKED DIAGNOSTICS v_error_message = MESSAGE_TEXT;
                RAISE WARNING '[Job %] Error in procedure % for step %: %', job.id, v_proc_to_call, v_step_rec.name, v_error_message;
                UPDATE public.import_job SET 
                    state = 'failed',
                    error = jsonb_build_object('error_in_analysis_step', format('Error during analysis step %s (proc: %s): %s', v_step_rec.name, v_proc_to_call::text, v_error_message))::TEXT
                WHERE id = job.id;
                RETURN FALSE; -- Don't re-raise, just return failure
            END;
        END IF;

        -- If no rows were processed, this step is complete. Clear current_step_code to return to discovery mode.
        IF v_rows_processed = 0 THEN
            RAISE DEBUG '[Job %] Step % is complete. Clearing current_step_code to find next step.', job.id, job.current_step_code;
            UPDATE public.import_job SET current_step_code = NULL, current_step_priority = NULL WHERE id = job.id;
        END IF;

        RAISE DEBUG '[Job %] ----- import_job_analysis_phase END (rescheduling after execution) -----', job.id;
        RETURN TRUE; -- Always reschedule after executing a step to check for more work or find the next step.
    END IF;

    -- STAGE 2: DISCOVERY MODE
    -- If no step is being processed, find the next one with work.
    FOR v_step_rec IN SELECT * FROM jsonb_populate_recordset(NULL::public.import_step, v_steps) ORDER BY priority
    LOOP
        IF v_step_rec.analyse_procedure IS NULL THEN CONTINUE; END IF;

        -- Check if any rows need processing for this step.
        EXECUTE format($$SELECT EXISTS(SELECT 1 FROM public.%I WHERE state IN (%L, 'error') AND last_completed_priority < %L LIMIT 1)$$,
            job.data_table_name, v_current_phase_data_state, v_step_rec.priority)
        INTO v_rows_exist;

        IF v_rows_exist THEN
            -- Found the next step. Update the job and reschedule immediately.
            RAISE DEBUG '[Job %] Found next step: % (priority %). Updating job and rescheduling for execution.', job.id, v_step_rec.code, v_step_rec.priority;
            UPDATE public.import_job SET current_step_code = v_step_rec.code, current_step_priority = v_step_rec.priority WHERE id = job.id;

            RAISE DEBUG '[Job %] ----- import_job_analysis_phase END (rescheduling to start new step) -----', job.id;
            RETURN TRUE; -- The next run will execute this step.
        END IF;
    END LOOP;

    -- If the loop completes, no steps have any pending work. The phase is done.
    RAISE DEBUG '[Job %] Analysis phase processing pass complete. No more work found.', job.id;
    RAISE DEBUG '[Job %] ----- import_job_analysis_phase END (phase complete) -----', job.id;
    RETURN FALSE;
END;
$function$
;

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
            GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT,
                                  error_context = PG_EXCEPTION_CONTEXT;
            RAISE WARNING '[Job %] Error processing batch %: %. Context: %. Marking batch rows as error and failing job.',
                job.id, v_current_batch, error_message, error_context;

            EXECUTE format($$
                UPDATE public.%1$I
                SET state = 'error', errors = COALESCE(errors, '{}'::jsonb) || %2$L
                WHERE batch_seq = %3$L
            $$, job.data_table_name,
                jsonb_build_object('process_batch_error', error_message, 'context', error_context),
                v_current_batch);

            UPDATE public.import_job
            SET error = jsonb_build_object('error_in_processing_batch', error_message, 'context', error_context)::TEXT,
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
;

CREATE OR REPLACE PROCEDURE admin.import_job_process_batch(IN job import_job, IN p_batch_seq integer)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    targets JSONB;
    target_rec RECORD;
    proc_to_call REGPROC;
    error_message TEXT;
    v_should_disable_triggers BOOLEAN;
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

        -- Since this is one transaction, any error will roll back the entire batch.
        EXECUTE format('CALL %s($1, $2, $3)', proc_to_call) USING job.id, p_batch_seq, target_rec.code;
    END LOOP;

    -- Re-enable triggers if they were disabled.
    IF v_should_disable_triggers THEN
        RAISE DEBUG '[Job %] Re-enabling FK triggers.', job.id;
        CALL admin.enable_temporal_triggers();
    END IF;

    RAISE DEBUG '[Job %] Batch processing complete.', job.id;
END;
$procedure$
;

-- A job dated by its time frame names the frame and its dates, as the job froze them.
CREATE OR REPLACE FUNCTION import.file_column_uses(job import_job, column_names text[])
 RETURNS TABLE(ordinal integer, column_name text, use import_job_column_use, data_column text, reason text)
 LANGUAGE sql
 STABLE
AS $function$
    WITH file AS (
        SELECT row_number() OVER (ORDER BY f.ordinality)::integer AS ordinal, trim(f.name) AS column_name
          FROM unnest(file_column_uses.column_names) WITH ORDINALITY AS f(name, ordinality)
         WHERE trim(f.name) <> ''
    ), source AS (
        SELECT sc->>'column_name' AS column_name, (sc->>'id')::integer AS id
          FROM jsonb_array_elements(COALESCE(job.definition_snapshot->'import_source_column_list', '[]'::jsonb)) AS sc
    ), mapping AS (
        SELECT (item.mapping->>'source_column_id')::integer AS source_column_id,
               item.target_data_column->>'column_name' AS data_column,
               (item.target_data_column->>'step_id')::integer AS step_id
          FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
               AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
         WHERE item.target_data_column->>'purpose' = 'source_input'
    ), job_filled AS (
        -- A data column the job fills itself, from a fixed value or the job's own default.
        SELECT m.data_column, st->>'code' AS step_code
          FROM mapping AS m
          LEFT JOIN jsonb_array_elements(COALESCE(job.definition_snapshot->'import_step_list', '[]'::jsonb)) AS st
                 ON (st->>'id')::integer = m.step_id
         WHERE m.source_column_id IS NULL
    )
    SELECT f.ordinal,
           f.column_name,
           CASE WHEN m.data_column IS NOT NULL THEN 'used'
                WHEN s.id IS NOT NULL THEN 'ignored'
                WHEN jf.data_column IS NOT NULL THEN 'filled_by_job'
                ELSE 'unknown'
           END::public.import_job_column_use,
           m.data_column,
           CASE WHEN m.data_column IS NOT NULL OR s.id IS NOT NULL THEN NULL
                -- A data column is named <column>_raw after the file column that fills it.
                WHEN jf.data_column IS NOT NULL THEN
                    -- The frame as the job froze it (definition_snapshot->'time_frame'); an older job's
                    -- snapshot holds the relative_period shape, named by name_when_input.
                    CASE WHEN jf.step_code = 'valid_time' AND job.time_frame_ident IS NOT NULL
                             THEN format('The job takes its dates from its time frame %s, %s to %s',
                                         COALESCE(job.definition_snapshot->'time_frame'->>'name',
                                                  job.definition_snapshot->'time_frame'->>'name_when_input',
                                                  job.time_frame_ident),
                                         COALESCE(job.default_valid_from::text, job.definition_snapshot->'time_frame'->>'valid_from'),
                                         COALESCE(job.default_valid_to::text, job.definition_snapshot->'time_frame'->>'valid_to'))
                         WHEN jf.step_code = 'valid_time' AND job.default_valid_from IS NOT NULL
                             THEN format('The job gives its dates itself, %s to %s', job.default_valid_from, job.default_valid_to)
                         WHEN jf.step_code = 'valid_time'
                             THEN 'The job gives its dates itself'
                         ELSE 'The job gives this value itself'
                    END
                WHEN EXISTS (SELECT 1 FROM public.stat_definition AS sd WHERE sd.code = f.column_name AND NOT sd.enabled)
                    THEN format('Statistical variable %s is disabled', f.column_name)
                ELSE (
                    -- An identifier column is <code> or <prefix>_<code>, e.g. tax_ident and
                    -- legal_unit_tax_ident for the type tax_ident.
                    SELECT format('Identifier type %s is disabled', eit.code)
                      FROM public.external_ident_type AS eit
                     WHERE NOT eit.enabled AND f.column_name ~ ('(^|_)' || eit.code || '$')
                     ORDER BY length(eit.code) DESC
                     LIMIT 1)
           END
      FROM file AS f
      LEFT JOIN source AS s ON s.column_name = f.column_name
      LEFT JOIN mapping AS m ON m.source_column_id = s.id
      LEFT JOIN job_filled AS jf ON s.id IS NULL AND jf.data_column = f.column_name || '_raw'
     ORDER BY f.ordinal;
$function$
;

END;
