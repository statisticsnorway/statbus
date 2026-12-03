-- Migration 20261203101908: the review holds back warning rows with action hold (yzga6e)
--
-- A job approved for its OK rows held back its warning rows as action skip, state error, so they
-- read as errors. Held back is the review's decision: action hold. The row stays analysed, in no
-- batch, with no error and its warnings kept. Rows held back by 20261202192742 are moved to that form.
BEGIN;

COMMENT ON TYPE public.import_job_approved_rows IS 'Which rows the person reviewing an import job approved for processing:
- ok: only rows with neither error nor warning. Rows with a warning are held back (action hold, state analysed, no error, warnings kept) so they can be fixed and loaded again.
- ok_and_warning: rows with no error, with or without a warning.
Rows with an error are processed under neither.';

COMMENT ON COLUMN public.import_job.held_back_warning_row_count IS 'Rows with a warning held back because the job was approved for its OK rows only: the rows with action hold in its data table (public.import_row_action_type); 0 when approved for OK and warning rows, NULL before approval. error_count does not include them.';

-- Every existing data table takes the CHECK that admin.import_job_generate below writes for new ones:
-- an analysed row on hold is in no batch. Then the rows held back by 20261202192742 (action skip,
-- state error, no error, warnings kept, in a job approved for OK rows) take the hold form.
DO $repair$
DECLARE
    v_job record;
BEGIN
    FOR v_job IN
        SELECT j.id, j.data_table_name, j.approved_rows,
               EXISTS (SELECT 1 FROM pg_constraint AS c
                       WHERE c.conrelid = to_regclass(format('public.%I', j.data_table_name))
                         AND c.conname = 'chk_batch_seq_state_action') AS has_check
        FROM public.import_job AS j
        WHERE to_regclass(format('public.%I', j.data_table_name)) IS NOT NULL
        ORDER BY j.id
    LOOP
        IF v_job.has_check THEN EXECUTE format($$
            ALTER TABLE public.%1$I
            DROP CONSTRAINT chk_batch_seq_state_action,
            ADD CONSTRAINT chk_batch_seq_state_action CHECK (
              CASE state
                WHEN 'pending' THEN batch_seq IS NULL AND action IS NULL
                WHEN 'analysing' THEN batch_seq IS NOT NULL
                WHEN 'analysed' THEN action IS NOT NULL AND (batch_seq IS NOT NULL OR action = 'hold')
                WHEN 'error' THEN TRUE
                WHEN 'processing' THEN action = 'use' AND batch_seq IS NOT NULL
                WHEN 'processed' THEN action = 'use' AND batch_seq IS NOT NULL
                ELSE FALSE
              END
            )
        $$, v_job.data_table_name /* %1$I */);
        END IF;
        IF v_job.approved_rows = 'ok' THEN
            EXECUTE format($$
                UPDATE public.%1$I
                SET action = 'hold', state = 'analysed'
                WHERE action = 'skip' AND state = 'error'
                  AND (errors IS NULL OR errors = '{}'::jsonb)
                  AND warnings IS NOT NULL AND warnings <> '{}'::jsonb
            $$, v_job.data_table_name /* %1$I */);
        END IF;
    END LOOP;
END;
$repair$;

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

CREATE OR REPLACE FUNCTION admin.import_job_assign_batch_seq(p_data_table_name text, p_batch_size integer, p_for_processing boolean DEFAULT false, p_new_state import_data_state DEFAULT NULL::import_data_state, p_reset_priority boolean DEFAULT false)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_total_rows INTEGER;
    v_extra_sets TEXT := '';
BEGIN
    -- Build optional SET clauses for atomic multi-column update
    IF p_new_state IS NOT NULL THEN
        v_extra_sets := v_extra_sets || format(', state = %L', p_new_state);
    END IF;
    IF p_reset_priority THEN
        v_extra_sets := v_extra_sets || ', last_completed_priority = 0';
    END IF;

    IF p_for_processing THEN
        -- For processing phase: assign batch_seq only to rows with action = 'use'.
        -- NULL out batch_seq for skipped rows. These rows should already be in 'error' state
        -- (set by analyse_external_idents when action='skip'), but we defensively ensure it here
        -- to satisfy the CHECK constraint (which requires batch_seq IS NOT NULL for 'analysing' state).
        -- Rows on hold (public.import_row_action_type) stay analysed, in no batch.
        EXECUTE format($$UPDATE public.%1$I SET batch_seq = NULL, state = 'error' WHERE action IS DISTINCT FROM 'use' AND action IS DISTINCT FROM 'hold' AND state != 'error'$$, p_data_table_name);
        
        -- Re-assign batch_seq to 'use' rows, optionally updating state and priority atomically.
        EXECUTE format($$
            WITH numbered AS (
                SELECT row_id, 
                       ((row_number() OVER (ORDER BY row_id) - 1) / %2$L + 1)::INTEGER as batch_num
                FROM public.%1$I
                WHERE action = 'use'
            )
            UPDATE public.%1$I dt
            SET batch_seq = numbered.batch_num %3$s
            FROM numbered
            WHERE dt.row_id = numbered.row_id
        $$, p_data_table_name, p_batch_size, v_extra_sets);
    ELSE
        -- For analysis phase: assign batch_seq to ALL rows, optionally updating state atomically.
        EXECUTE format($$
            UPDATE public.%1$I
            SET batch_seq = ((row_id - 1) / %2$L + 1)::INTEGER %3$s
            WHERE true -- every row: the analysis phase numbers all rows
        $$, p_data_table_name, p_batch_size, v_extra_sets);
    END IF;
    
    GET DIAGNOSTICS v_total_rows = ROW_COUNT;
    RETURN v_total_rows;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.get_import_job_progress(job_id integer)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    job public.import_job;
    row_states json;
BEGIN
    -- Get the job details
    SELECT * INTO job FROM public.import_job WHERE id = job_id;
    IF NOT FOUND THEN
        RETURN json_build_object('error', format('Import job %s not found', job_id));
    END IF;

    -- Get row state counts including analysis states
    EXECUTE format(
        'SELECT json_build_object(
            ''pending'', COUNT(*) FILTER (WHERE state = ''pending''),
            ''analysing'', COUNT(*) FILTER (WHERE state = ''analysing''),
            ''analysed'', COUNT(*) FILTER (WHERE state = ''analysed'' AND action IS DISTINCT FROM ''hold''),
            ''held_back'', COUNT(*) FILTER (WHERE action = ''hold''),
            ''processing'', COUNT(*) FILTER (WHERE state = ''processing''),
            ''processed'', COUNT(*) FILTER (WHERE state = ''processed''),
            ''error'', COUNT(*) FILTER (WHERE state = ''error'')
        ) FROM public.%I',
        job.data_table_name
    ) INTO row_states;

    -- Return detailed progress information
    RETURN json_build_object(
        'job_id', job.id,
        'state', job.state,
        'total_rows', job.total_rows,
        'analysis_completed_pct', job.analysis_completed_pct,
        'analysis_rows_per_sec', job.analysis_rows_per_sec,
        'imported_rows', job.imported_rows,
        'import_completed_pct', job.import_completed_pct,
        'import_rows_per_sec', job.import_rows_per_sec,
        'last_progress_update', job.last_progress_update,
        'row_states', row_states
    );
END;
$function$
;

CREATE OR REPLACE FUNCTION admin.import_job_generate(job import_job)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'admin', 'pg_temp'
AS $function$
DECLARE
    create_upload_table_stmt text;
    create_data_table_stmt text;
    add_separator BOOLEAN := FALSE;
    col_rec RECORD;
    source_col_rec RECORD;
BEGIN
    RAISE DEBUG '[Job %] Generating tables: %, %', job.id, job.upload_table_name, job.data_table_name;

    -- 1. Create Upload Table using job.definition_snapshot as the single source of truth
    RAISE DEBUG '[Job %] Generating upload table % from snapshot', job.id, job.upload_table_name;
    -- row_id numbers each line as it arrives, so row N is line N of the file. No file supplies it:
    -- an upload names the file's columns, and COPY gives the next number to every line it reads.
    -- The table's physical order is not the file's (COPY can place a later line in free space on
    -- an earlier page), so row_id is the only record of the file's order.
    create_upload_table_stmt := format('CREATE TABLE public.%I (row_id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY', job.upload_table_name);
    add_separator := TRUE;

    FOR source_col_rec IN
        SELECT * FROM jsonb_to_recordset(job.definition_snapshot->'import_source_column_list')
            AS x(id int, definition_id int, column_name text, priority int, created_at timestamptz, updated_at timestamptz)
        ORDER BY priority
    LOOP
        IF add_separator THEN
            create_upload_table_stmt := create_upload_table_stmt || ', ';
        END IF;
        create_upload_table_stmt := create_upload_table_stmt || format('%I TEXT', source_col_rec.column_name);
        add_separator := TRUE;
    END LOOP;
    create_upload_table_stmt := create_upload_table_stmt || ');';

    RAISE DEBUG '[Job %] Upload table DDL: %', job.id, create_upload_table_stmt;
    EXECUTE create_upload_table_stmt;

    -- Add triggers to upload table
    EXECUTE format($$
        CREATE TRIGGER %I
        BEFORE INSERT ON public.%I FOR EACH STATEMENT
        EXECUTE FUNCTION admin.check_import_job_state_for_insert(%L);$$,
        job.upload_table_name || '_check_state_before_insert', job.upload_table_name, job.slug);
    EXECUTE format($$
        CREATE TRIGGER %I
        AFTER INSERT ON public.%I FOR EACH STATEMENT
        EXECUTE FUNCTION admin.update_import_job_state_after_insert(%L);$$,
        job.upload_table_name || '_update_state_after_insert', job.upload_table_name, job.slug);
    RAISE DEBUG '[Job %] Added triggers to upload table %', job.id, job.upload_table_name;

    -- 2. Create Data Table using job.definition_snapshot as the single source of truth
    RAISE DEBUG '[Job %] Generating data table % from snapshot', job.id, job.data_table_name;
    -- Add row_id as the first column and primary key
    create_data_table_stmt := format('CREATE TABLE public.%I (row_id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY, batch_seq INTEGER, ', job.data_table_name);
    add_separator := FALSE; -- Reset for data table columns

    -- Add columns based on import_data_column records from the job's definition snapshot.
    -- The snapshot list is already correctly ordered by step priority then column priority.
    FOR col_rec IN
        SELECT *
        FROM jsonb_to_recordset(job.definition_snapshot->'import_data_column_list') AS x(
            id integer,
            step_id int,
            priority int,
            column_name text,
            column_type text,
            purpose public.import_data_column_purpose,
            is_nullable boolean,
            default_value text,
            is_uniquely_identifying boolean,
            created_at timestamptz,
            updated_at timestamptz
        )
    LOOP
        IF add_separator THEN
            create_data_table_stmt := create_data_table_stmt || ', ';
        END IF;
        create_data_table_stmt := create_data_table_stmt || format('%I %s', col_rec.column_name, col_rec.column_type);
        IF NOT col_rec.is_nullable THEN
            create_data_table_stmt := create_data_table_stmt || ' NOT NULL';
        END IF;
        IF col_rec.default_value IS NOT NULL THEN
            create_data_table_stmt := create_data_table_stmt || format(' DEFAULT %s', col_rec.default_value);
        END IF;
        add_separator := TRUE;
    END LOOP;

    -- Add the CHECK constraint for batch_seq/state/action consistency
    create_data_table_stmt := create_data_table_stmt || $constraint$,
    CONSTRAINT chk_batch_seq_state_action CHECK (
      CASE state
        WHEN 'pending' THEN batch_seq IS NULL AND action IS NULL
        WHEN 'analysing' THEN batch_seq IS NOT NULL
        WHEN 'analysed' THEN action IS NOT NULL AND (batch_seq IS NOT NULL OR action = 'hold')
        WHEN 'error' THEN TRUE
        WHEN 'processing' THEN action = 'use' AND batch_seq IS NOT NULL
        WHEN 'processed' THEN action = 'use' AND batch_seq IS NOT NULL
        ELSE FALSE
      END
    )$constraint$;

    create_data_table_stmt := create_data_table_stmt || ');';

    RAISE DEBUG '[Job %] Data table DDL: %', job.id, create_data_table_stmt;
    EXECUTE create_data_table_stmt;


  -- Create composite index (state, last_completed_priority, batch_seq) for efficient batch selection.
  -- The batch selection query uses: WHERE state IN ('analysing', 'error') AND last_completed_priority < priority
  -- and then SELECT MIN(batch_seq), so having batch_seq in the index allows index-only scans.
  EXECUTE format($$CREATE INDEX ON public.%1$I (state, last_completed_priority, batch_seq)$$, job.data_table_name /* %1$I */);
  RAISE DEBUG '[Job %] Added composite index (state, last_completed_priority, batch_seq) to data table %', job.id, job.data_table_name;

  -- The GIST index on row_id has been removed. The `analyse_valid_time` procedure,
  -- which was the sole user of this index via the `<@` operator, has been refactored
  -- to use an `unnest`/`JOIN` strategy that leverages the much faster B-tree primary key index.

  -- Add GIST index on daterange(valid_from, valid_until) for efficient temporal_merge lookups.
  EXECUTE format('CREATE INDEX ON public.%I USING GIST (daterange(valid_from, valid_until, ''[)''))', job.data_table_name);
  RAISE DEBUG '[Job %] Added GIST index on validity daterange to data table %', job.id, job.data_table_name;

  EXECUTE format('CREATE INDEX ON public.%I (batch_seq) WHERE batch_seq IS NOT NULL', job.data_table_name);
  RAISE DEBUG '[Job %] Added btree index on batch_seq for efficient processing phase lookups %', job.id, job.data_table_name;

  -- Create indexes on uniquely identifying source_input columns to speed up lookups within analysis steps.
  FOR col_rec IN
      SELECT (x->>'column_name')::TEXT as column_name
      FROM jsonb_array_elements(job.definition_snapshot->'import_data_column_list') x
      WHERE x->>'purpose' = 'source_input' AND (x->>'is_uniquely_identifying')::boolean IS TRUE
  LOOP
      RAISE DEBUG '[Job %] Adding index on uniquely identifying source column: %', job.id, col_rec.column_name;
      EXECUTE format('CREATE INDEX ON public.%I (%I)', job.data_table_name, col_rec.column_name);
  END LOOP;

  -- Add recommended performance indexes.
  BEGIN
      -- Add index on founding_row_id. This helps with error propagation and is now a standard column.
      EXECUTE format(
          $$ CREATE INDEX ON public.%1$I (founding_row_id) WHERE founding_row_id IS NOT NULL $$,
          job.data_table_name
      );
      RAISE DEBUG '[Job %] Added founding_row_id index to data table %.', job.id, job.data_table_name;

      -- The partial indexes on (COALESCE(founding_row_id, row_id)) have been removed.
      -- They were specific to a previous, more complex batching strategy and are no longer
      -- used by the simplified batch selection queries, which now efficiently use the
      -- composite index on (state, last_completed_priority, batch_seq).

      -- NOTE: The (state, action, row_id) index has been removed. It was designed for the old
      -- row_id-based batching approach. The new batch_seq approach uses the composite index
      -- (state, last_completed_priority, batch_seq) for batch selection instead.
  END;

  -- Grant direct permissions to the job owner on the upload table to allow COPY FROM
  DECLARE
      job_user_role_name TEXT;
  BEGIN
      SELECT u.email INTO job_user_role_name
      FROM auth.user u
      WHERE u.id = job.user_id;

      IF job_user_role_name IS NOT NULL THEN
          EXECUTE format($$GRANT ALL ON TABLE public.%I TO %I$$, job.upload_table_name, job_user_role_name);
          RAISE DEBUG '[Job %] Granted ALL on % to role %', job.id, job.upload_table_name, job_user_role_name;
      ELSE
          RAISE WARNING '[Job %] Could not find user role for user_id %, cannot grant permissions on %',
                        job.id, job.user_id, job.upload_table_name;
      END IF;
  END;

  -- Grant admin_user ALL on the upload table so admins can upload to any job
  EXECUTE format($$GRANT ALL ON TABLE public.%I TO admin_user$$, job.upload_table_name);
  RAISE DEBUG '[Job %] Granted ALL on % to admin_user', job.id, job.upload_table_name;

  -- Apply standard RLS to the data table
  PERFORM admin.add_rls_regular_user_can_edit(job.data_table_name::regclass);
  RAISE DEBUG '[Job %] Applied RLS to data table %', job.id, job.data_table_name;

  -- Ensure the new tables are available through PostgREST
  NOTIFY pgrst, 'reload schema';
  RAISE DEBUG '[Job %] Notified PostgREST to reload schema', job.id;
END;
$function$
;

END;
