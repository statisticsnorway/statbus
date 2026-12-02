```sql
CREATE OR REPLACE PROCEDURE import.analyse_status(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_update_count INT := 0;
    v_skipped_update_count INT := 0;
    v_error_count INT := 0;
    v_default_status_id INT;
    v_error_keys_to_clear_arr TEXT[] := ARRAY['status_code_raw'];
BEGIN
    RAISE DEBUG '[Job %] analyse_status (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    -- Find the step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'status';
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] status step not found in snapshot', p_job_id;
    END IF;

    -- Get default status_id
    SELECT id INTO v_default_status_id FROM public.status WHERE assigned_by_default = true AND enabled = true LIMIT 1;
    RAISE DEBUG '[Job %] analyse_status: Default status_id found: %', p_job_id, v_default_status_id;

    v_sql := format($$
        WITH
        batch_data AS (
            SELECT dt.row_id, dt.status_code_raw AS status_code
            FROM public.%1$I dt
            WHERE dt.batch_seq = $1
              AND dt.action IS DISTINCT FROM 'skip'
        ),
        distinct_codes AS (
            SELECT status_code AS code
            FROM batch_data
            WHERE NULLIF(status_code, '') IS NOT NULL
            GROUP BY 1
        ),
        resolved_codes AS (
            SELECT
                dc.code,
                s.id as resolved_id
            FROM distinct_codes dc
            LEFT JOIN public.status s ON s.code = dc.code AND s.enabled = true
        ),
        status_lookup AS (
            SELECT
                bd.row_id as data_row_id,
                rc.resolved_id as resolved_status_id_by_code
            FROM batch_data bd
            LEFT JOIN resolved_codes rc ON bd.status_code = rc.code
        )
        UPDATE public.%1$I dt SET
            -- dbmsxy 1b: the status the row gives. No code: none, and the merge leaves status out, so
            -- a new unit or an added stretch takes the column default (public.status_assigned_by_default)
            -- and an existing unit keeps its stored statuses. A blank cell in a status column under
            -- Empty clears gives the default, as an insert without the column would (owner 2026-12-01 15:25).
            status_id = CASE
                            WHEN NULLIF(dt.status_code_raw, '') IS NOT NULL THEN COALESCE(sl.resolved_status_id_by_code, %2$L::INTEGER)
                            WHEN %5$L::boolean THEN %2$L::INTEGER
                        END,
            action = CASE
                        WHEN (NULLIF(dt.status_code_raw, '') IS NOT NULL OR %5$L::boolean)
                             AND sl.resolved_status_id_by_code IS NULL AND %2$L::INTEGER IS NULL
                        THEN 'skip'::public.import_row_action_type
                        WHEN %5$L::boolean AND NULLIF(dt.status_code_raw, '') IS NOT NULL AND sl.resolved_status_id_by_code IS NULL
                        THEN 'skip'::public.import_row_action_type
                        ELSE dt.action
                     END,
            state = CASE
                        WHEN (NULLIF(dt.status_code_raw, '') IS NOT NULL OR %5$L::boolean)
                             AND sl.resolved_status_id_by_code IS NULL AND %2$L::INTEGER IS NULL
                        THEN 'error'::public.import_data_state
                        WHEN %5$L::boolean AND NULLIF(dt.status_code_raw, '') IS NOT NULL AND sl.resolved_status_id_by_code IS NULL
                        THEN 'error'::public.import_data_state
                        ELSE 'analysing'::public.import_data_state
                    END,
            -- A status given must be valid. Under Empty keeps an unknown code takes the default status
            -- with a warning naming it; under Empty clears it refuses the row (owner 2026-12-01 22:02),
            -- as would no default status.
            errors = CASE
                        WHEN %5$L::boolean AND NULLIF(dt.status_code_raw, '') IS NOT NULL AND sl.resolved_status_id_by_code IS NULL THEN
                            dt.errors || jsonb_build_object('status_code_raw', 'The status ''' || dt.status_code_raw || ''' is not a status in use. Fix the code, or leave the cell empty to clear the stored status (this job clears what a cell leaves empty, "Empty clears").')
                        WHEN (NULLIF(dt.status_code_raw, '') IS NOT NULL OR %5$L::boolean)
                             AND sl.resolved_status_id_by_code IS NULL AND %2$L::INTEGER IS NULL THEN
                            dt.errors || jsonb_build_object('status_code_raw',
                                'No status is marked as the default, and this row gives '
                                || COALESCE('the unknown status ''' || NULLIF(dt.status_code_raw, '') || '''', 'an empty status') || '. Give one of the statuses in use.')
                        ELSE
                            dt.errors - %3$L::TEXT[]
                    END,
            warnings = CASE
                    WHEN NOT %5$L::boolean AND NULLIF(dt.status_code_raw, '') IS NOT NULL AND sl.resolved_status_id_by_code IS NULL AND %2$L::INTEGER IS NOT NULL THEN
                        dt.warnings || jsonb_build_object('status_code_raw', dt.status_code_raw)
                    ELSE
                        dt.warnings - 'status_code_raw'
                END,
            last_completed_priority = %4$L::INTEGER -- Always v_step.priority
        FROM status_lookup sl
        WHERE dt.row_id = sl.data_row_id;
    $$,
        v_data_table_name /* %1$I */,            -- Table used in both CTE and UPDATE
        v_default_status_id /* %2$L */,          -- Default status_id (reused in many places)
        v_error_keys_to_clear_arr /* %3$L */,    -- Keys to clear from error JSON
        v_step.priority /* %4$L */,              -- last_completed_priority
        -- An empty status cell returns the unit to the default only under Empty clears, in a file with a status column.
        v_job.empty_cells = 'upsert' AND EXISTS (
            SELECT 1 FROM public.import_job_column AS jc
             WHERE jc.job_id = v_job.id AND jc.use = 'used' AND jc.data_column = 'status_code_raw') /* %5$L */
    );

    RAISE DEBUG '[Job %] analyse_status: Single-pass batch update for non-skipped rows: %', p_job_id, v_sql;

    BEGIN
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_status: Updated % non-skipped rows in single pass.', p_job_id, v_update_count;

        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name /* %1$I */, v_error_keys_to_clear_arr /* %2$L */);
        RAISE DEBUG '[Job %] analyse_status: Counting errors in batch with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql
        INTO v_error_count
        USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_status: Estimated errors in this step for batch: %', p_job_id, v_error_count;

    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_status: Error during single-pass batch update: %', p_job_id, SQLERRM;
        UPDATE public.import_job
        SET error = jsonb_build_object('analyse_status_batch_error', SQLERRM)::TEXT,
            state = 'failed'
        WHERE id = p_job_id;
        RAISE DEBUG '[Job %] analyse_status: Marked job as failed due to error: %', p_job_id, SQLERRM;
        -- Don't re-raise - job is marked as failed
    END;

    -- Unconditionally advance priority for all rows in batch to ensure progress
    v_sql := format($$
        UPDATE public.%1$I dt SET
            last_completed_priority = %2$L
        WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L;
    $$, v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
    RAISE DEBUG '[Job %] analyse_status: Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;
    GET DIAGNOSTICS v_skipped_update_count = ROW_COUNT;
    RAISE DEBUG '[Job %] analyse_status: Advanced last_completed_priority for % total rows in batch.', p_job_id, v_skipped_update_count;

    -- Propagate errors to all rows of a new entity if one fails (best-effort)
    BEGIN
        CALL import.propagate_fatal_error_to_entity_batch(p_job_id, v_data_table_name, p_batch_seq, v_error_keys_to_clear_arr, 'analyse_status');
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_status: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    RAISE DEBUG '[Job %] analyse_status (Batch): Finished analysis for batch. Errors newly marked: %', p_job_id, v_error_count;
END;
$procedure$
```
