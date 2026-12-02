-- dbmsxy (owner 2026-12-02 13:44): which units a job may touch is the job's own choice. One definition serves
-- both; the upload page offers Create and update or Update only under Advanced, before the file is sent.
-- public.import_job.strategy holds it: taken from the definition when the job states none
-- (admin.import_job_derive), changeable while the job waits for its file (admin.import_job_strategy_fixed),
-- and read by every step that once read the definition's.
BEGIN;

ALTER TABLE public.import_job ADD COLUMN strategy public.import_strategy;
-- Every job so far imported by its definition's strategy, kept in its snapshot.
UPDATE public.import_job AS j
   SET strategy = (j.definition_snapshot->'import_definition'->>'strategy')::public.import_strategy
 WHERE j.strategy IS NULL;
ALTER TABLE public.import_job ALTER COLUMN strategy SET NOT NULL;
COMMENT ON COLUMN public.import_job.strategy IS
'Which units this job may touch: insert_or_update ("Create and update") adds units the register lacks and updates the others; update_only ("Update only") changes units that exist and needs only their identifier in the file. The job''s own choice, made under Advanced on the upload page; a job created without one takes its definition''s (import_definition.strategy, admin.import_job_derive). Fixed once the file is sent (admin.import_job_strategy_fixed): the file''s header was checked against it.';

CREATE FUNCTION admin.import_job_strategy_fixed()
RETURNS trigger
LANGUAGE plpgsql
AS $import_job_strategy_fixed$
BEGIN
    IF NEW.strategy IS DISTINCT FROM OLD.strategy AND OLD.state <> 'waiting_for_upload' THEN
        RAISE EXCEPTION 'Job % has its file: which units it may touch can no longer change (it was %).', OLD.slug, OLD.strategy
            USING ERRCODE = 'check_violation',
                  HINT = 'Clone the job''s settings, choose again, and upload the file to the clone.';
    END IF;
    RETURN NEW;
END;
$import_job_strategy_fixed$;

COMMENT ON FUNCTION admin.import_job_strategy_fixed() IS
'Refuses a change of public.import_job.strategy once the job has left waiting_for_upload: the file''s header was checked against the strategy (admin.import_job_state_file_columns) and its rows analysed by it.';

CREATE TRIGGER import_job_strategy_fixed
BEFORE UPDATE OF strategy ON public.import_job
FOR EACH ROW EXECUTE FUNCTION admin.import_job_strategy_fixed();

CREATE OR REPLACE PROCEDURE import.analyse_legal_relationship(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    v_sql TEXT;
    v_error_keys_to_clear_arr TEXT[] := ARRAY[
        'missing_influencing_tax_ident',
        'unknown_influencing_tax_ident',
        'missing_influenced_tax_ident',
        'unknown_influenced_tax_ident',
        'missing_rel_type_code',
        'unknown_rel_type_code',
        'invalid_percentage',
        'duplicate_primary_controller'
    ];
    v_warning_keys_arr TEXT[] := ARRAY['rel_type_code'];
BEGIN
    RAISE DEBUG '[Job %] analyse_legal_relationship (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    SELECT * INTO v_definition FROM jsonb_populate_record(NULL::public.import_definition, v_job.definition_snapshot->'import_definition');

    SELECT * INTO v_step
    FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list')
    WHERE code = 'legal_relationship';
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] legal_relationship target step not found in snapshot', p_job_id; END IF;

    -- STEP 1: Materialize batch data into temp table
    IF to_regclass('pg_temp.t_lr_batch_data') IS NOT NULL THEN DROP TABLE t_lr_batch_data; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_lr_batch_data ON COMMIT DROP AS
        SELECT dt.row_id,
               dt.influencing_tax_ident_raw,
               dt.influenced_tax_ident_raw,
               dt.rel_type_code_raw,
               dt.percentage_raw,
               dt.valid_from,
               dt.valid_until
        FROM %I dt
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip';
    $$, v_data_table_name);
    EXECUTE v_sql USING p_batch_seq;
    ANALYZE t_lr_batch_data;

    -- STEP 2: Resolve distinct tax_idents to legal_unit IDs
    IF to_regclass('pg_temp.t_lr_influencing_ids') IS NOT NULL THEN DROP TABLE t_lr_influencing_ids; END IF;
    CREATE TEMP TABLE t_lr_influencing_ids ON COMMIT DROP AS
    WITH distinct_idents AS (
        SELECT DISTINCT NULLIF(TRIM(influencing_tax_ident_raw), '') AS tax_ident
        FROM t_lr_batch_data
        WHERE NULLIF(TRIM(influencing_tax_ident_raw), '') IS NOT NULL
    )
    SELECT
        di.tax_ident,
        lu.id AS legal_unit_id
    FROM distinct_idents AS di
    LEFT JOIN public.external_ident AS ei
        ON ei.ident = di.tax_ident
        AND ei.type_id = (SELECT id FROM public.external_ident_type WHERE code = 'tax_ident')
    LEFT JOIN public.legal_unit AS lu
        ON lu.id = ei.legal_unit_id
        AND lu.valid_range @> CURRENT_DATE;
    ANALYZE t_lr_influencing_ids;

    IF to_regclass('pg_temp.t_lr_influenced_ids') IS NOT NULL THEN DROP TABLE t_lr_influenced_ids; END IF;
    CREATE TEMP TABLE t_lr_influenced_ids ON COMMIT DROP AS
    WITH distinct_idents AS (
        SELECT DISTINCT NULLIF(TRIM(influenced_tax_ident_raw), '') AS tax_ident
        FROM t_lr_batch_data
        WHERE NULLIF(TRIM(influenced_tax_ident_raw), '') IS NOT NULL
    )
    SELECT
        di.tax_ident,
        lu.id AS legal_unit_id
    FROM distinct_idents AS di
    LEFT JOIN public.external_ident AS ei
        ON ei.ident = di.tax_ident
        AND ei.type_id = (SELECT id FROM public.external_ident_type WHERE code = 'tax_ident')
    LEFT JOIN public.legal_unit AS lu
        ON lu.id = ei.legal_unit_id
        AND lu.valid_range @> CURRENT_DATE;
    ANALYZE t_lr_influenced_ids;

    -- Resolve rel_type codes
    IF to_regclass('pg_temp.t_lr_type_ids') IS NOT NULL THEN DROP TABLE t_lr_type_ids; END IF;
    CREATE TEMP TABLE t_lr_type_ids ON COMMIT DROP AS
    WITH distinct_codes AS (
        SELECT DISTINCT NULLIF(TRIM(rel_type_code_raw), '') AS code
        FROM t_lr_batch_data
        WHERE NULLIF(TRIM(rel_type_code_raw), '') IS NOT NULL
    )
    SELECT
        dc.code,
        lrt.id AS type_id
    FROM distinct_codes AS dc
    LEFT JOIN public.legal_rel_type AS lrt ON lrt.code = dc.code AND lrt.enabled;
    ANALYZE t_lr_type_ids;

    -- STEP 3: Main update with resolved values and existing relationship lookup
    v_sql := format($SQL$
        WITH lookups AS (
            SELECT
                bd.row_id AS data_row_id,
                infl.legal_unit_id AS influencing_id,
                infld.legal_unit_id AS influenced_id,
                tp.type_id,
                CASE
                    WHEN NULLIF(TRIM(bd.percentage_raw), '') IS NOT NULL THEN
                        CASE
                            WHEN bd.percentage_raw ~ '^\s*[0-9]+(\.[0-9]+)?\s*$' THEN
                                TRIM(bd.percentage_raw)::numeric(5,2)
                            ELSE NULL
                        END
                    ELSE NULL
                END AS percentage,
                NULLIF(TRIM(bd.influencing_tax_ident_raw), '') IS NULL AS missing_influencing,
                NULLIF(TRIM(bd.influenced_tax_ident_raw), '') IS NULL AS missing_influenced,
                NULLIF(TRIM(bd.rel_type_code_raw), '') IS NULL AS missing_rel_type,
                NULLIF(TRIM(bd.influencing_tax_ident_raw), '') IS NOT NULL AND infl.legal_unit_id IS NULL AS unknown_influencing,
                NULLIF(TRIM(bd.influenced_tax_ident_raw), '') IS NOT NULL AND infld.legal_unit_id IS NULL AS unknown_influenced,
                NULLIF(TRIM(bd.rel_type_code_raw), '') IS NOT NULL AND tp.type_id IS NULL AS unknown_rel_type,
                NULLIF(TRIM(bd.percentage_raw), '') IS NOT NULL
                    AND NOT (bd.percentage_raw ~ '^\s*[0-9]+(\.[0-9]+)?\s*$')
                    AS invalid_percentage,
                -- Look up existing legal_relationship by natural key with overlapping time range
                lr.id AS existing_legal_relationship_id
            FROM t_lr_batch_data AS bd
            LEFT JOIN t_lr_influencing_ids AS infl ON infl.tax_ident = NULLIF(TRIM(bd.influencing_tax_ident_raw), '')
            LEFT JOIN t_lr_influenced_ids AS infld ON infld.tax_ident = NULLIF(TRIM(bd.influenced_tax_ident_raw), '')
            LEFT JOIN t_lr_type_ids AS tp ON tp.code = NULLIF(TRIM(bd.rel_type_code_raw), '')
            LEFT JOIN public.legal_relationship AS lr
                ON lr.influencing_id = infl.legal_unit_id
                AND lr.influenced_id = infld.legal_unit_id
                AND lr.type_id = tp.type_id
                AND lr.valid_range && daterange(bd.valid_from, bd.valid_until, '[)')
        ),
        -- Deduplicate: if multiple existing relationships match (e.g., split ranges),
        -- pick the one with the earliest valid_from
        deduped AS (
            SELECT DISTINCT ON (data_row_id) *
            FROM lookups
            ORDER BY data_row_id, existing_legal_relationship_id ASC NULLS LAST
        )
        UPDATE public.%1$I dt SET
            influencing_id = l.influencing_id,
            influenced_id = l.influenced_id,
            type_id = l.type_id,
            percentage = l.percentage,
            legal_relationship_id = l.existing_legal_relationship_id,
            state = CASE
                WHEN l.missing_influencing OR l.unknown_influencing
                  OR l.missing_influenced OR l.unknown_influenced
                  OR l.missing_rel_type OR l.unknown_rel_type
                  OR l.invalid_percentage
                THEN 'error'::public.import_data_state
                ELSE 'analysing'::public.import_data_state
            END,
            action = CASE
                WHEN l.missing_influencing OR l.unknown_influencing
                  OR l.missing_influenced OR l.unknown_influenced
                  OR l.missing_rel_type OR l.unknown_rel_type
                  OR l.invalid_percentage
                THEN 'skip'::public.import_row_action_type
                ELSE 'use'::public.import_row_action_type
            END,
            operation = CASE
                WHEN l.missing_influencing OR l.unknown_influencing
                  OR l.missing_influenced OR l.unknown_influenced
                  OR l.missing_rel_type OR l.unknown_rel_type
                  OR l.invalid_percentage
                THEN NULL
                WHEN l.existing_legal_relationship_id IS NOT NULL
                THEN CASE %4$L::public.import_strategy
                    WHEN 'insert_or_update' THEN 'update'::public.import_row_operation_type
                    WHEN 'update_only' THEN 'update'::public.import_row_operation_type
                    ELSE 'replace'::public.import_row_operation_type
                END
                ELSE 'insert'::public.import_row_operation_type
            END,
            errors = (dt.errors - %2$L::TEXT[])
                || CASE WHEN l.missing_influencing THEN jsonb_build_object('missing_influencing_tax_ident', 'influencing_tax_ident is required') ELSE '{}'::jsonb END
                || CASE WHEN l.unknown_influencing THEN jsonb_build_object('unknown_influencing_tax_ident', 'No legal unit found for influencing_tax_ident') ELSE '{}'::jsonb END
                || CASE WHEN l.missing_influenced THEN jsonb_build_object('missing_influenced_tax_ident', 'influenced_tax_ident is required') ELSE '{}'::jsonb END
                || CASE WHEN l.unknown_influenced THEN jsonb_build_object('unknown_influenced_tax_ident', 'No legal unit found for influenced_tax_ident') ELSE '{}'::jsonb END
                || CASE WHEN l.missing_rel_type THEN jsonb_build_object('missing_rel_type_code', 'rel_type_code is required') ELSE '{}'::jsonb END
                || CASE WHEN l.unknown_rel_type THEN jsonb_build_object('unknown_rel_type_code', 'Unknown rel_type_code') ELSE '{}'::jsonb END
                || CASE WHEN l.invalid_percentage THEN jsonb_build_object('invalid_percentage', 'percentage must be a number 0-100') ELSE '{}'::jsonb END,
            warnings = CASE
                WHEN l.unknown_rel_type THEN jsonb_strip_nulls((dt.warnings - %3$L::TEXT[]) || jsonb_build_object('rel_type_code', dt.rel_type_code_raw))
                ELSE dt.warnings - %3$L::TEXT[]
            END
        FROM deduped AS l
        WHERE dt.row_id = l.data_row_id;
    $SQL$, v_data_table_name, v_error_keys_to_clear_arr, v_warning_keys_arr, v_job.strategy);

    BEGIN
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_legal_relationship: Updated % rows in batch.', p_job_id, v_update_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_legal_relationship: Error during batch update: %', p_job_id, SQLERRM;
        UPDATE public.import_job SET error = jsonb_build_object('analyse_legal_relationship_batch_error', SQLERRM)::TEXT, state = 'failed' WHERE id = p_job_id;
    END;

    -- STEP 3b (STATBUS-178): tier-1 duplicate PRIMARY controller detection.
    -- A unit can have only ONE primary influencer of a given type at overlapping time
    -- (the DEFERRABLE exclusion legal_relationship_influenced_primary_excl). Without this
    -- check the conflict reached process_legal_relationship, where sql_saga.temporal_merge
    -- hit the exclusion and the EXCEPTION handler failed the WHOLE batch (STATBUS-120).
    -- Catch it here per-row so valid rows still import.
    --
    -- Overlap predicate BYTE-MIRRORS the constraint: (influenced_id =, type_id =,
    -- valid_range &&) among PRIMARY-only rows. Half-open ranges mean adjacent periods
    -- ([a,b) then [b,c)) do NOT conflict, exactly like the exclusion. primary-ness is
    -- derived from the RESOLVED legal_rel_type.primary_influencer_only (trigger-
    -- denormalized onto legal_relationship; the batch row does not carry it).
    --   Intra-batch conflict (distinct influencing_id, overlapping) -> BOTH rows error:
    --     a CSV has no principled ordering, so the pair is ambiguous; the operator resolves.
    --   vs-EXISTING conflict -> only the INCOMING row errors: the existing row passed the
    --     gate before and is settled truth. Same-influencing_id repeats are OUT of scope
    --     (temporal_merge idempotency territory) -- the distinct-influencing_id filter drops them.
    v_sql := format($SQL$
        WITH primary_rows AS (
            SELECT
                dt.row_id,
                dt.influencing_id,
                dt.influenced_id,
                dt.type_id,
                daterange(dt.valid_from, dt.valid_until, '[)') AS vr
            FROM public.%1$I AS dt
            JOIN public.legal_rel_type AS lrt
                ON lrt.id = dt.type_id AND lrt.primary_influencer_only IS TRUE
            WHERE dt.batch_seq = $1
              AND dt.action = 'use'
              AND dt.influencing_id IS NOT NULL
              AND dt.influenced_id IS NOT NULL
              AND dt.type_id IS NOT NULL
        ),
        intra_batch_conflicts AS (
            -- equality-keyed self-join within (influenced_id, type_id); overlapping range;
            -- a DIFFERENT influencing unit -> the pair is ambiguous, both rows error.
            SELECT DISTINCT a.row_id
            FROM primary_rows AS a
            JOIN primary_rows AS b
                ON a.influenced_id = b.influenced_id
               AND a.type_id = b.type_id
               AND a.influencing_id <> b.influencing_id
               AND a.vr && b.vr
        ),
        existing_conflicts AS (
            -- GiST-probed EXISTS on the exclusion's own index; a different influencing unit
            -- already holds the primary slot over an overlapping period -> the incoming row errors.
            SELECT pr.row_id
            FROM primary_rows AS pr
            WHERE EXISTS (
                SELECT 1
                FROM public.legal_relationship AS lr
                WHERE lr.primary_influencer_only IS TRUE
                  AND lr.influenced_id = pr.influenced_id
                  AND lr.type_id = pr.type_id
                  AND lr.influencing_id <> pr.influencing_id
                  AND lr.valid_range && pr.vr
            )
        ),
        conflicts AS (
            SELECT row_id FROM intra_batch_conflicts
            UNION
            SELECT row_id FROM existing_conflicts
        )
        UPDATE public.%1$I dt SET
            state = 'error'::public.import_data_state,
            action = 'skip'::public.import_row_action_type,
            operation = NULL,
            errors = dt.errors || jsonb_build_object(
                'duplicate_primary_controller',
                'Another legal unit is already the primary influencer of this influenced unit for the same relationship type over an overlapping period. A unit may have only one primary influencer per type at a time; resolve which controller is correct.')
        FROM conflicts AS c
        WHERE dt.row_id = c.row_id;
    $SQL$, v_data_table_name);
    BEGIN
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_legal_relationship: Flagged % duplicate-primary-controller rows.', p_job_id, v_update_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_legal_relationship: Error during duplicate-primary detection: %', p_job_id, SQLERRM;
    END;

    -- STEP 4: Compute founding_row_id for rows with same natural key in the batch.
    -- When multiple rows share (influencing_id, influenced_id, type_id) -- e.g., different
    -- temporal periods for the same relationship -- they must be linked via founding_row_id
    -- so temporal_merge knows they belong to the same entity.
    -- Offset of 1000000000 avoids collision between legal_relationship IDs and row_ids,
    -- matching the pattern used in analyse_external_idents.
    v_sql := format($SQL$
        WITH entity_groups AS (
            SELECT
                dt.row_id,
                dt.influencing_id,
                dt.influenced_id,
                dt.type_id,
                COALESCE(
                    dt.legal_relationship_id + 1000000000,
                    MIN(dt.row_id) OVER (
                        PARTITION BY dt.influencing_id, dt.influenced_id, dt.type_id
                    )
                ) AS computed_founding_id
            FROM public.%1$I AS dt
            WHERE dt.batch_seq = $1
              AND dt.action = 'use'
              AND dt.influencing_id IS NOT NULL
              AND dt.influenced_id IS NOT NULL
              AND dt.type_id IS NOT NULL
        )
        UPDATE public.%1$I dt SET
            founding_row_id = eg.computed_founding_id
        FROM entity_groups AS eg
        WHERE dt.row_id = eg.row_id
          AND dt.founding_row_id IS DISTINCT FROM eg.computed_founding_id;
    $SQL$, v_data_table_name);
    BEGIN
        EXECUTE v_sql USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_legal_relationship: Set founding_row_id for batch rows.', p_job_id;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_legal_relationship: Error during founding_row_id computation: %', p_job_id, SQLERRM;
    END;

    -- Advance priority for all batch rows
    v_sql := format('UPDATE public.%1$I dt SET last_completed_priority = %2$L WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L',
                    v_data_table_name, v_step.priority);
    EXECUTE v_sql USING p_batch_seq;

    -- Count errors
    BEGIN
        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name, v_error_keys_to_clear_arr);
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_legal_relationship: Error during error count: %', p_job_id, SQLERRM;
    END;

    RAISE DEBUG '[Job %] analyse_legal_relationship (Batch): Finished analysis for batch. Total errors: %', p_job_id, v_error_count;
END;
$procedure$
;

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
            WHEN 'insert_or_replace' THEN 'MERGE_ENTITY_REPLACE'::sql_saga.temporal_merge_mode
            WHEN 'replace_only' THEN 'REPLACE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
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
        v_sql := format($$UPDATE public.%1$I dt SET state = 'error'::public.import_data_state, errors = errors || jsonb_build_object('batch_error_process_activity', %2$L) WHERE dt.batch_seq = %3$L$$,
                        v_data_table_name, /* %1$I */
                        error_message,     /* %2$L */
                        p_batch_seq        /* %3$L */
        );
        RAISE DEBUG '[Job %] process_activity: Marking rows as error in exception handler with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        -- Mark the job as failed
        UPDATE public.import_job
        SET error = jsonb_build_object('process_activity_error', error_message, 'step_code', p_step_code)::TEXT,
            state = 'failed'
        WHERE id = p_job_id;
        -- Don't re-raise - job is marked as failed
    END;

    RAISE DEBUG '[Job %] process_activity (Batch): Finished for step %. Total Processed: %, Errors: %',
        p_job_id, p_step_code, v_update_count + v_error_count, v_error_count;
END;
$procedure$
;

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
            WHEN 'insert_or_replace' THEN 'MERGE_ENTITY_REPLACE'::sql_saga.temporal_merge_mode
            WHEN 'replace_only' THEN 'REPLACE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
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
        v_sql := format($$UPDATE public.%1$I dt SET state = 'error'::public.import_data_state, errors = errors || jsonb_build_object('batch_error_process_contact', %2$L) WHERE dt.batch_seq = $1$$,
                        v_data_table_name, /* %1$I */
                        error_message      /* %2$L */
        );
        RAISE DEBUG '[Job %] process_contact: Marking rows as error in exception handler with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        -- Mark the job as failed
        UPDATE public.import_job
        SET error = jsonb_build_object('process_contact_error', error_message)::TEXT,
            state = 'failed'
        WHERE id = p_job_id;
        -- Don't re-raise - job is marked as failed
    END;

    RAISE DEBUG '[Job %] process_contact (Batch): Finished for step %. Total Processed: %, Errors: %',
        p_job_id, p_step_code, v_update_count + v_error_count, v_error_count;
END;
$procedure$
;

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
            WHEN 'insert_or_replace' THEN 'MERGE_ENTITY_REPLACE'::sql_saga.temporal_merge_mode
            WHEN 'replace_only' THEN 'REPLACE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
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
        -- concurrent writer between analyse and process), so surface the constraint NAME in the
        -- job error rather than a generic unhandled_error_* -- the gap is then recognizable on sight.
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT, v_constraint_name = CONSTRAINT_NAME;
        RAISE WARNING '[Job %] process_legal_relationship: Unhandled error (constraint %): %', p_job_id, COALESCE(NULLIF(v_constraint_name, ''), '-'), replace(error_message, '%', '%%');
        BEGIN
            v_sql := format($$UPDATE public.%1$I dt SET state = 'error'::public.import_data_state, errors = errors || jsonb_build_object('unhandled_error_process_legal_relationship', %2$L) WHERE dt.batch_seq = $1 AND dt.state != 'error'::public.import_data_state$$,
                           v_data_table_name, error_message);
            EXECUTE v_sql USING p_batch_seq;
        EXCEPTION WHEN OTHERS THEN
            RAISE WARNING '[Job %] process_legal_relationship: Failed to mark rows as error: %', p_job_id, SQLERRM;
        END;
        UPDATE public.import_job SET error = jsonb_build_object(
            CASE WHEN NULLIF(v_constraint_name, '') IS NOT NULL
                 THEN 'process_legal_relationship_constraint_violation_' || v_constraint_name
                 ELSE 'process_legal_relationship_unhandled_error' END,
            error_message)::TEXT, state = 'failed' WHERE id = p_job_id;
    END;

    v_duration_ms := (EXTRACT(EPOCH FROM (clock_timestamp() - v_start_time)) * 1000);
    RAISE DEBUG '[Job %] process_legal_relationship (Batch): Finished in % ms. Success: %, Errors: %', p_job_id, round(v_duration_ms, 2), v_update_count, v_error_count;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.process_statistical_variables(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_stat_data_cols JSONB;
    v_sql TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    error_message TEXT;
    v_job_mode public.import_mode;
    v_stat_def RECORD;
    v_select_lu_id_expr TEXT;
    v_select_est_id_expr TEXT;
    v_source_view_name TEXT;
    v_relevant_rows_count INT;
    v_all_stat_error_keys TEXT[];
    v_pk_id_col_name TEXT;
    v_merge_mode sql_saga.temporal_merge_mode;
    v_value_column_name TEXT;
BEGIN
    RAISE DEBUG '[Job %] process_statistical_variables (Batch): Starting for batch_seq %', p_job_id, p_batch_seq;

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
        v_select_lu_id_expr := 'NULL::INTEGER';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSIF v_job_mode = 'establishment_informal' THEN
        v_select_lu_id_expr := 'NULL::INTEGER';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSIF v_job_mode = 'generic_unit' THEN
        v_select_lu_id_expr := 'dt.legal_unit_id';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSE
        RAISE EXCEPTION '[Job %] process_statistical_variables: Unhandled job mode % for unit ID selection.', p_job_id, v_job_mode;
    END IF;

    -- Find step and data column details from snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] Step % not found in snapshot', p_job_id, p_step_code; END IF;
    
    -- Filter data columns for just this step
    SELECT jsonb_agg(elem) INTO v_stat_data_cols
    FROM jsonb_array_elements(v_job.definition_snapshot->'import_data_column_list') as elem
    WHERE (elem->>'step_id')::int = v_step.id;

    RAISE DEBUG '[Job %] process_statistical_variables: Data columns for step % from snapshot: %', p_job_id, p_step_code, v_stat_data_cols;

    -- Loop over each statistical variable defined for this import and process it.
    FOR v_stat_def IN
        WITH source_cols AS (
            SELECT
                replace(elem->>'column_name', '_raw', '') as stat_code
            FROM jsonb_array_elements(v_stat_data_cols) elem
            WHERE elem->>'purpose' = 'source_input'
        )
        SELECT
            sda.id as stat_definition_id,
            sda.code as stat_code,
            sda.type as stat_type
        FROM source_cols sc
        JOIN public.stat_definition_enabled sda ON sda.code = sc.stat_code
    LOOP
        RAISE DEBUG '[Job %] process_statistical_variables: Found stat variable to process: %', p_job_id, v_stat_def;

        v_source_view_name := 'temp_stat_source_view_' || v_stat_def.stat_code;
        v_pk_id_col_name := 'stat_for_unit_' || v_stat_def.stat_code || '_id';
        -- Create a dedicated, updatable VIEW for this specific statistical variable.
        -- This view MUST contain all four `value_*` columns to match the target table's
        -- business key signature, allowing sql_saga to correctly coalesce adjacent identical records.
        v_sql := format($$
            CREATE OR REPLACE TEMP VIEW %1$I AS
            SELECT
                dt.row_id,
                dt.founding_row_id,
                dt.%7$I AS id,
                %2$s AS legal_unit_id,
                %3$s AS establishment_id,
                %4$L::INTEGER AS stat_definition_id,
                CASE WHEN %5$L = 'int'    THEN dt.%8$I ELSE NULL END AS value_int,
                CASE WHEN %5$L = 'float'  THEN dt.%8$I ELSE NULL END AS value_float,
                CASE WHEN %5$L = 'bool'   THEN dt.%8$I ELSE NULL END AS value_bool,
                CASE WHEN %5$L = 'string' THEN dt.%8$I ELSE NULL END AS value_string,
                dt.valid_from, dt.valid_to, dt.valid_until,
                dt.data_source_id,
                dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
                dt.errors, dt.merge_status
            FROM public.%6$I dt
            WHERE dt.batch_seq = %9$L
              AND dt.action = 'use'
              AND dt.%8$I IS NOT NULL;
        $$,
            v_source_view_name,           /* %1$I */
            v_select_lu_id_expr,          /* %2$s */
            v_select_est_id_expr,         /* %3$s */
            v_stat_def.stat_definition_id, /* %4$L */
            v_stat_def.stat_type,           /* %5$L */
            v_data_table_name,              /* %6$I */
            v_pk_id_col_name,             /* %7$I */
            v_stat_def.stat_code,          /* %8$I */
            p_batch_seq                    /* %9$L */
        );
        RAISE DEBUG '[Job %] process_statistical_variables: Creating source view for stat "%": %', p_job_id, v_stat_def.stat_code, v_sql;
        EXECUTE v_sql;

        v_sql := format('SELECT count(*) FROM %I', v_source_view_name);
        RAISE DEBUG '[Job %] process_statistical_variables: Counting relevant rows for stat "%" with SQL: %', p_job_id, v_stat_def.stat_code, v_sql;
        EXECUTE v_sql INTO v_relevant_rows_count;
        IF v_relevant_rows_count = 0 THEN
            RAISE DEBUG '[Job %] process_statistical_variables: No usable data for stat ''%'' in this batch. Skipping.', p_job_id, v_stat_def.stat_code;
            CONTINUE;
        END IF;

        RAISE DEBUG '[Job %] process_statistical_variables: Calling sql_saga.temporal_merge for % rows for stat ''%''.', p_job_id, v_relevant_rows_count, v_stat_def.stat_code;

        BEGIN
            v_merge_mode := CASE v_job.strategy
                WHEN 'insert_or_replace' THEN 'MERGE_ENTITY_REPLACE'::sql_saga.temporal_merge_mode
                WHEN 'replace_only' THEN 'REPLACE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
                WHEN 'insert_or_update' THEN 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode
                WHEN 'update_only' THEN 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- dbmsxy: the strategy gates the unit (import.analyse_external_idents skips a row whose unit does not exist); a statistical value is a piece of an existing unit, inserted or updated
                ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode
            END;
            RAISE DEBUG '[Job %] process_statistical_variables: Determined merge mode % for stat %', p_job_id, v_merge_mode, v_stat_def.stat_code;

            CALL sql_saga.temporal_merge(
                target_table => 'public.stat_for_unit'::regclass,
                source_table => v_source_view_name::regclass,
                primary_identity_columns => ARRAY['id'],
                natural_identity_columns => ARRAY['stat_definition_id', 'legal_unit_id', 'establishment_id'],
                mode => v_merge_mode,
                row_id_column => 'row_id',
                founding_id_column => 'founding_row_id',
                update_source_with_identity => true,
                update_source_with_feedback => true,
                feedback_status_column => 'merge_status',
                feedback_status_key => 'stat_' || v_stat_def.stat_code,
                feedback_error_column => 'errors',
                feedback_error_key => 'stat_' || v_stat_def.stat_code
            );

            -- Feedback is written directly back to the data table by sql_saga, no need for manual UPDATE.

        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
            RAISE WARNING '[Job %] process_statistical_variables: Error during temporal_merge for stat ''%'': %. SQLSTATE: %', p_job_id, v_stat_def.stat_code, error_message, SQLSTATE;
            v_sql := format($$
                UPDATE public.%1$I dt
                SET errors = dt.errors || jsonb_build_object(%2$L, %3$L)
                FROM %4$I v
                WHERE dt.row_id = v.row_id;
            $$, v_data_table_name, 'stat_' || v_stat_def.stat_code, error_message, v_source_view_name);
            RAISE DEBUG '[Job %] process_statistical_variables: Marking rows as error in exception handler for stat "%" with SQL: %', p_job_id, v_stat_def.stat_code, v_sql;
            EXECUTE v_sql;
        END;
    END LOOP;

    -- Final update to set state for any rows that accumulated errors during the loop
    v_all_stat_error_keys := ARRAY(
        SELECT 'stat_' || sda.code
        FROM jsonb_array_elements(v_stat_data_cols) idc
        JOIN public.stat_definition_enabled sda ON sda.code = replace((idc.value->>'column_name'), '_raw', '')
        WHERE idc.value->>'purpose' = 'source_input'
    );

    -- Only update rows with action = 'use' to satisfy CHECK constraint:
    -- state = 'processing' requires action = 'use' AND batch_seq IS NOT NULL
    v_sql := format($$
        UPDATE public.%1$I dt
        SET state = (CASE
                        WHEN dt.errors ?| %2$L THEN 'error'
                        ELSE 'processing'
                    END)::public.import_data_state
        WHERE dt.batch_seq = $1 AND dt.action = 'use';
    $$,
        v_data_table_name,       /* %1$I */
        v_all_stat_error_keys    /* %2$L */
    );
    RAISE DEBUG '[Job %] process_statistical_variables: Final state update with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;

    v_sql := format($$SELECT count(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND dt.errors ?| %2$L $$,
        v_data_table_name,       /* %1$I */
        v_all_stat_error_keys    /* %2$L */
    );
    RAISE DEBUG '[Job %] process_statistical_variables: Final error count with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_error_count USING p_batch_seq;

    v_sql := format('SELECT count(*) FROM public.%1$I dt WHERE dt.batch_seq = $1', v_data_table_name);
    RAISE DEBUG '[Job %] process_statistical_variables: Final total count with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_update_count USING p_batch_seq;
    v_update_count := v_update_count - v_error_count;

    RAISE DEBUG '[Job %] process_statistical_variables (Batch): Finished for step %. Total rows affected: %, Errors: %',
        p_job_id, p_step_code, v_update_count, v_error_count;
END;
$procedure$
;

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
    -- The payload is the columns the file gives (import.patch_source_column); a column the file does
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
            import.patch_source_column('name', 'legal_unit_id', ARRAY['name_raw'], v_listed),
            import.patch_source_column('birth_date', 'legal_unit_id', ARRAY['birth_date_raw'], v_listed),
            import.patch_source_column('death_date', 'legal_unit_id', ARRAY['death_date_raw'], v_listed),
            import.patch_source_column('sector_id', 'legal_unit_id', ARRAY['sector_code_raw'], v_listed),
            import.patch_source_column('unit_size_id', 'legal_unit_id', ARRAY['unit_size_code_raw'], v_listed),
            import.patch_source_column('status_id', 'legal_unit_id', ARRAY['status_code_raw'], v_listed),
            import.patch_source_column('legal_form_id', 'legal_unit_id', ARRAY['legal_form_code_raw'], v_listed),
            import.patch_source_column('data_source_id', 'legal_unit_id', ARRAY['data_source_code_raw'], v_listed)), '') || ',', '') /* %3$s */);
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
        -- carries only the columns the file gives (import.patch_source_column), so a column absent from
        -- the file is untouched in both. Strategies that may insert merge the entity; update_only and
        -- replace_only act on the portion of time of units that exist.
        v_merge_mode := CASE
            WHEN v_job.strategy IN ('update_only', 'replace_only') AND v_job.empty_cells = 'upsert' THEN 'UPDATE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.strategy IN ('update_only', 'replace_only') THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.empty_cells = 'upsert' THEN 'MERGE_ENTITY_UPSERT'::sql_saga.temporal_merge_mode
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- insert_or_replace, insert_or_update, insert_only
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
        -- Attempt to mark individual data rows as error (best effort)
        BEGIN
            v_sql := format($$UPDATE public.%1$I dt SET state = %2$L, errors = errors || jsonb_build_object('unhandled_error_process_lu', %3$L) WHERE dt.batch_seq = $1 AND dt.state != 'error'$$, -- LCP not changed here
                           v_data_table_name /* %1$I */, 'error'::public.import_data_state /* %2$L */, error_message /* %3$L */);
            RAISE DEBUG '[Job %] process_legal_unit: Marking rows as error in exception handler with SQL: %', p_job_id, v_sql;
            EXECUTE v_sql USING p_batch_seq;
        EXCEPTION WHEN OTHERS THEN
            RAISE WARNING '[Job %] process_legal_unit: Failed to mark individual data rows as error after unhandled exception: %', p_job_id, SQLERRM;
        END;
        -- Mark the job as failed
        UPDATE public.import_job
        SET error = jsonb_build_object('process_legal_unit_unhandled_error', error_message)::TEXT,
            state = 'failed'
        WHERE id = p_job_id;
        RAISE DEBUG '[Job %] process_legal_unit: Marked job as failed due to unhandled error: %', p_job_id, error_message;
        -- Don't re-raise - job is marked as failed
    END;

    -- The framework now handles advancing priority for all rows, including 'skip'. No update needed here.

    -- The source view reads this job's data table; it ends with the batch, not with the job's tables.
    DROP VIEW IF EXISTS pg_temp.temp_lu_source_view;

    v_duration_ms := (EXTRACT(EPOCH FROM (clock_timestamp() - v_start_time)) * 1000);
    RAISE DEBUG '[Job %] process_legal_unit (Batch): Finished in % ms. Success: %, Errors: %',
        p_job_id, round(v_duration_ms, 2), v_update_count, v_error_count;
END;
$procedure$
;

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
    -- The payload is the columns the file gives (import.patch_source_column); a column the file does
    -- not give is left out of the source, so the merge leaves it untouched.
    v_listed := import.listed_raw_columns(v_job);
    v_payload := COALESCE(NULLIF(concat_ws(', ',
        import.patch_source_column('name', 'establishment_id', ARRAY['name_raw'], v_listed),
        import.patch_source_column('birth_date', 'establishment_id', ARRAY['birth_date_raw'], v_listed),
        import.patch_source_column('death_date', 'establishment_id', ARRAY['death_date_raw'], v_listed),
        import.patch_source_column('sector_id', 'establishment_id', ARRAY['sector_code_raw'], v_listed),
        import.patch_source_column('unit_size_id', 'establishment_id', ARRAY['unit_size_code_raw'], v_listed),
        import.patch_source_column('status_id', 'establishment_id', ARRAY['status_code_raw'], v_listed),
        import.patch_source_column('data_source_id', 'establishment_id', ARRAY['data_source_code_raw'], v_listed)), '') || ',', '');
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
                import.patch_source_column('legal_unit_id', 'establishment_id', ARRAY['legal_unit_tax_ident_raw', 'legal_unit_stat_ident_raw'], v_listed),
                import.patch_source_column('primary_for_legal_unit', 'establishment_id', ARRAY['legal_unit_tax_ident_raw', 'legal_unit_stat_ident_raw'], v_listed)), '') || ',', '') /* %1$s */,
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
        -- carries only the columns the file gives (import.patch_source_column), so a column absent from
        -- the file is untouched in both. Strategies that may insert merge the entity; update_only and
        -- replace_only act on the portion of time of units that exist.
        v_merge_mode := CASE
            WHEN v_job.strategy IN ('update_only', 'replace_only') AND v_job.empty_cells = 'upsert' THEN 'UPDATE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.strategy IN ('update_only', 'replace_only') THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.empty_cells = 'upsert' THEN 'MERGE_ENTITY_UPSERT'::sql_saga.temporal_merge_mode
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- insert_or_replace, insert_or_update, insert_only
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
        -- Attempt to mark individual data rows as error (best effort)
        BEGIN
            v_sql := format($$UPDATE public.%1$I dt SET state = 'error'::public.import_data_state, errors = errors || jsonb_build_object('unhandled_error_process_est', %2$L) WHERE dt.batch_seq = $1 AND dt.state != 'error'::public.import_data_state$$,
                           v_data_table_name, /* %1$I */
                           error_message      /* %2$L */
            );
            RAISE DEBUG '[Job %] process_establishment: Marking rows as error in exception handler with SQL: %', p_job_id, v_sql;
            EXECUTE v_sql USING p_batch_seq;
        EXCEPTION WHEN OTHERS THEN
            RAISE WARNING '[Job %] process_establishment: Failed to mark batch rows as error after unhandled exception: %', p_job_id, SQLERRM;
        END;
        -- Mark the job as failed
        UPDATE public.import_job
        SET error = jsonb_build_object('process_establishment_unhandled_error', error_message)::TEXT,
            state = 'failed'
        WHERE id = p_job_id;
        RAISE DEBUG '[Job %] process_establishment: Marked job as failed due to unhandled error: %', p_job_id, error_message;
        -- Don't re-raise - job is marked as failed
    END;

    -- The framework now handles advancing priority for all rows.
    -- The source view reads this job's data table; it ends with the batch, not with the job's tables.
    DROP VIEW IF EXISTS pg_temp.temp_es_source_view;
    v_duration_ms := (EXTRACT(EPOCH FROM (clock_timestamp() - v_start_time)) * 1000);
    RAISE DEBUG '[Job %] process_establishment (Batch): Finished in % ms. Success: %, Errors: %', p_job_id, round(v_duration_ms, 2), v_update_count, v_error_count;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_external_idents(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_snapshot JSONB;
    v_data_table_name TEXT;
    v_relevant_row_ids INTEGER[]; -- For holistic execution
    v_ident_data_cols JSONB;
    v_col_rec RECORD;
    v_sql TEXT;
    v_update_count INT := 0;
    v_error_count INT := 0;
    v_skipped_update_count INT := 0;
    v_unpivot_sql TEXT;
    v_add_separator BOOLEAN;
    v_error_row_ids INTEGER[] := ARRAY[]::INTEGER[];
    v_error_keys_to_clear_arr TEXT[]; -- Will be populated dynamically
    v_has_lu_id_col BOOLEAN := FALSE;
    v_has_est_id_col BOOLEAN := FALSE;
    v_set_clause TEXT;
    v_strategy public.import_strategy;
    v_job_mode public.import_mode;
    -- Hierarchical processing variables
    v_hier_type RECORD;
    v_hier_unpivot_sql TEXT;
    v_labels_array TEXT[];
    v_label TEXT;
    v_label_index INT;
    v_unique_units BOOLEAN;
    v_hier_select_cols TEXT;
    v_hier_concat_expr TEXT;
    v_hier_validation_expr TEXT;
    v_hier_allornone_check TEXT;
    v_path_col_name TEXT;
BEGIN
    -- Clean up any lingering temp tables from a previous failed run in this session,
    -- using to_regclass to avoid noisy NOTICEs if the tables don't exist.
    IF to_regclass('pg_temp.temp_relevant_rows') IS NOT NULL THEN DROP TABLE temp_relevant_rows; END IF;
    IF to_regclass('pg_temp.temp_unpivoted_idents') IS NOT NULL THEN DROP TABLE temp_unpivoted_idents; END IF;
    IF to_regclass('pg_temp.temp_batch_analysis') IS NOT NULL THEN DROP TABLE temp_batch_analysis; END IF;
    IF to_regclass('pg_temp.temp_propagated_errors') IS NOT NULL THEN DROP TABLE temp_propagated_errors; END IF;
    IF to_regclass('pg_temp.temp_entity_signatures') IS NOT NULL THEN DROP TABLE temp_entity_signatures; END IF;
    IF to_regclass('pg_temp.temp_raw_unpivoted_idents') IS NOT NULL THEN DROP TABLE temp_raw_unpivoted_idents; END IF;
    IF to_regclass('pg_temp.temp_hierarchical_validation') IS NOT NULL THEN DROP TABLE temp_hierarchical_validation; END IF;

    -- This is a HOLISTIC procedure. It is called once and processes all relevant rows for this step.
    -- The p_batch_seq parameter is ignored (it will be NULL).
    RAISE DEBUG '[Job %] analyse_external_idents (Holistic): Starting analysis for batch_seq %.', p_job_id, p_batch_seq;

    -- FUNDAMENTAL ALGORITHM IMPROVEMENT: Set optimal settings for external_idents processing
    PERFORM admin.set_optimal_external_idents_settings();

    -- Get job details and snapshot
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    -- Which units the job may touch: the job's own choice (public.import_job.strategy).
    v_strategy := v_job.strategy;
    v_job_mode := (v_job.definition_snapshot->'import_definition'->>'mode')::public.import_mode;

    -- Resolve unique_units: job column > definition snapshot > safe default
    v_unique_units := COALESCE(
        v_job.unique_units,
        (v_job.definition_snapshot->'import_definition'->>'unique_units')::boolean,
        TRUE  -- safe default
    );
    RAISE DEBUG '[Job %] analyse_external_idents: unique_units=%', p_job_id, v_unique_units;

    -- Find the target step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'external_idents';
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] external_idents target not found in snapshot', p_job_id;
    END IF;

    -- Holistic execution: materialize actionable rows for this step to avoid giant in-memory arrays.
    CREATE TEMP TABLE temp_relevant_rows (data_row_id INTEGER PRIMARY KEY) ON COMMIT DROP;
    v_sql := format($$INSERT INTO temp_relevant_rows
                    SELECT row_id FROM public.%1$I
                    WHERE action IS DISTINCT FROM 'skip' AND last_completed_priority < %2$L$$,
                   v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
    RAISE DEBUG '[Job %] analyse_external_idents: Materializing actionable rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;
    v_sql := 'SELECT COUNT(*) FROM temp_relevant_rows';
    RAISE DEBUG '[Job %] analyse_external_idents: Counting actionable rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_update_count;

    RAISE DEBUG '[Job %] analyse_external_idents: Holistic execution. Found % actionable rows to process for this step.',
        p_job_id, COALESCE(v_update_count, 0);

    IF COALESCE(v_update_count, 0) = 0 THEN
        RAISE DEBUG '[Job %] analyse_external_idents: No actionable rows to process.', p_job_id;
        -- Even if no rows are actionable, we MUST advance the priority for all rows pending this step to prevent an infinite loop.
        v_sql := format($$
            UPDATE public.%1$I dt SET
                last_completed_priority = %2$L
            WHERE dt.last_completed_priority < %2$L;
        $$, v_data_table_name, v_step.priority);
        RAISE DEBUG '[Job %] analyse_external_idents: Advancing priority for all pending rows to prevent loop. SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        RETURN;
    END IF;

    -- Check for existence of key columns in the _data table
    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = v_data_table_name AND column_name = 'legal_unit_id'
    ) INTO v_has_lu_id_col;
    RAISE DEBUG '[Job %] Data table % has legal_unit_id column: %', p_job_id, v_data_table_name, v_has_lu_id_col;

    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = v_data_table_name AND column_name = 'establishment_id'
    ) INTO v_has_est_id_col;
    RAISE DEBUG '[Job %] Data table % has establishment_id column: %', p_job_id, v_data_table_name, v_has_est_id_col;

    v_ident_data_cols := v_job.definition_snapshot->'import_data_column_list';

    IF v_ident_data_cols IS NULL OR jsonb_typeof(v_ident_data_cols) != 'array' THEN
        RAISE EXCEPTION '[Job %] Failed to load valid import_data_column_list from definition_snapshot', p_job_id;
    END IF;

    -- Filter data columns relevant to this step (both source_input and internal)
    SELECT jsonb_agg(value) INTO v_ident_data_cols
    FROM jsonb_array_elements(v_ident_data_cols) value
    WHERE (value->>'step_id')::int = v_step.id
      AND value->>'purpose' IN ('source_input', 'internal');

    IF v_ident_data_cols IS NULL OR jsonb_array_length(v_ident_data_cols) = 0 THEN
         RAISE DEBUG '[Job %] analyse_external_idents: No external ident data columns found in snapshot for step %. Skipping analysis.', p_job_id, v_step.id;
         v_sql := format($$UPDATE public.%1$I dt SET last_completed_priority = %2$L WHERE EXISTS (SELECT 1 FROM temp_relevant_rows tr WHERE tr.data_row_id = dt.row_id)$$,
                        v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
         RAISE DEBUG '[Job %] analyse_external_idents: Updating last_completed_priority for skipped rows (no columns) with SQL: %', p_job_id, v_sql;
         EXECUTE v_sql;
         RETURN;
    END IF;

    -- Build the list of error keys to clear, including all source_input columns for this step and general keys
    SELECT array_agg(value->>'column_name') INTO v_error_keys_to_clear_arr
    FROM jsonb_array_elements(v_ident_data_cols) value
    WHERE value->>'column_name' IS NOT NULL AND value->>'purpose' = 'source_input';

    v_error_keys_to_clear_arr := COALESCE(v_error_keys_to_clear_arr, ARRAY[]::TEXT[]) || ARRAY[
        'missing_identifier_value',
        'unknown_identifier_type',
        'inconsistent_legal_unit',
        'inconsistent_establishment',
        'ambiguous_unit_type',
        'invalid_hierarchical_characters',
        'hierarchical_depth_mismatch',
        'missing_hierarchical_components',
        'hierarchical_incomplete',
        'strategy_mismatch'
    ];
    SELECT array_agg(DISTINCT e) INTO v_error_keys_to_clear_arr FROM unnest(v_error_keys_to_clear_arr) e;
    RAISE DEBUG '[Job %] analyse_external_idents: Error keys to clear for this step: %', p_job_id, v_error_keys_to_clear_arr;

    -- Step 1: Unpivot provided identifiers and lookup existing units
    CREATE TEMP TABLE temp_unpivoted_idents (
        data_row_id INTEGER,
        ident_type_code TEXT,
        source_ident_code TEXT, -- The code/column name from the _data table e.g. 'tax_ident' or 'admin_statistical_path'
        ident_value TEXT,       -- For regular idents: the text value. For hierarchical: the ltree path as text
        ident_type_id INT,      -- Resolved ID from external_ident_type, NULL if source_ident_code is unknown
        resolved_lu_id INT,
        resolved_est_id INT,
        is_cross_type_conflict BOOLEAN,
        conflicting_unit_jsonb JSONB,
        conflicting_est_is_formal BOOLEAN DEFAULT FALSE,
        is_hierarchical BOOLEAN DEFAULT FALSE  -- Flag to distinguish hierarchical from regular
    ) ON COMMIT DROP;

    -- Create a temp table for the raw, unpivoted identifiers first.
    CREATE TEMP TABLE temp_raw_unpivoted_idents (
        data_row_id INT,
        source_ident_code TEXT,
        ident_type_code TEXT,
        ident_value TEXT,
        is_hierarchical BOOLEAN DEFAULT FALSE
    ) ON COMMIT DROP;

    -- ============================================================================
    -- Step 1a: Process REGULAR identifiers (single column per type)
    -- ============================================================================
    v_unpivot_sql := '';
    v_add_separator := FALSE;

    -- For regular external_idents step, the import_data_column.column_name is the raw source column (e.g., tax_ident_raw).
    -- We only process columns that correspond to REGULAR external_ident_types
    FOR v_col_rec IN
        SELECT
            value->>'column_name' as raw_column_name,
            replace(value->>'column_name', '_raw', '') as ident_code
        FROM jsonb_array_elements(v_ident_data_cols) value
        WHERE value->>'purpose' = 'source_input'
          AND value->>'column_name' LIKE '%_raw'
          -- Only include if this corresponds to a REGULAR external_ident_type
          AND EXISTS (
              SELECT 1 FROM public.external_ident_type_enabled eit
              WHERE eit.code = replace(value->>'column_name', '_raw', '')
                AND eit.shape = 'regular'
          )
    LOOP
        IF v_col_rec.raw_column_name IS NULL THEN
             RAISE DEBUG '[Job %] analyse_external_idents: Skipping column as its name is null.', p_job_id;
             CONTINUE;
        END IF;

        IF v_add_separator THEN v_unpivot_sql := v_unpivot_sql || ' UNION ALL '; END IF;
        v_unpivot_sql := v_unpivot_sql || format(
             $$SELECT dt.row_id,
                     %1$L AS source_column_name_in_data_table,
                     %2$L AS ident_type_code_to_join_on,
                     NULLIF(dt.%3$I, '') AS ident_value,
                     FALSE AS is_hierarchical
             FROM public.%4$I dt
             JOIN temp_relevant_rows tr ON tr.data_row_id = dt.row_id
             WHERE NULLIF(dt.%5$I, '') IS NOT NULL$$,
             v_col_rec.raw_column_name, -- %1$L Name of column in _data table
             v_col_rec.ident_code,      -- %2$L Code to join with external_ident_type
             v_col_rec.raw_column_name, -- %3$I Column to select value from
             v_data_table_name,         -- %4$I
             v_col_rec.raw_column_name  -- %5$I
        );
        v_add_separator := TRUE;
    END LOOP;

    -- ============================================================================
    -- Step 1b: Process HIERARCHICAL identifiers (multiple component columns per type)
    -- ============================================================================

    -- Create temp table to track hierarchical validation errors per row
    CREATE TEMP TABLE temp_hierarchical_validation (
        data_row_id INTEGER,
        type_code TEXT,
        error_jsonb JSONB,
        combined_path TEXT,  -- The concatenated ltree path if valid
        PRIMARY KEY (data_row_id, type_code)
    ) ON COMMIT DROP;

    -- Process each hierarchical identifier type
    FOR v_hier_type IN
        SELECT eit.id, eit.code, eit.labels
        FROM public.external_ident_type_enabled eit
        WHERE eit.shape = 'hierarchical'
          AND eit.labels IS NOT NULL
        ORDER BY eit.priority
    LOOP
        v_labels_array := string_to_array(ltree2text(v_hier_type.labels), '.');
        v_path_col_name := v_hier_type.code || '_path';

        RAISE DEBUG '[Job %] analyse_external_idents: Processing hierarchical type "%" with labels: %',
            p_job_id, v_hier_type.code, v_labels_array;

        -- Build the validation and concatenation SQL for this hierarchical type
        -- We need to:
        -- 1. Check if ANY components are provided (to determine if we should validate)
        -- 2. Check ALL-OR-NOTHING: if some provided, all must be provided
        -- 3. Validate ltree characters for each component
        -- 4. Concatenate into path

        v_hier_select_cols := '';
        v_hier_concat_expr := '';
        v_hier_validation_expr := '';
        v_hier_allornone_check := '';
        v_label_index := 0;

        FOREACH v_label IN ARRAY v_labels_array
        LOOP
            -- Build column references
            IF v_label_index > 0 THEN
                v_hier_concat_expr := v_hier_concat_expr || ' || ''.'' || ';
                v_hier_allornone_check := v_hier_allornone_check || ' OR ';
            END IF;

            v_hier_concat_expr := v_hier_concat_expr || format('COALESCE(NULLIF(dt.%I, ''''), '''')',
                v_hier_type.code || '_' || v_label || '_raw');

            v_hier_allornone_check := v_hier_allornone_check || format('NULLIF(dt.%I, '''') IS NOT NULL',
                v_hier_type.code || '_' || v_label || '_raw');

            -- Build validation expression for this component
            IF v_label_index > 0 THEN
                v_hier_validation_expr := v_hier_validation_expr || ' || ';
            END IF;
            v_hier_validation_expr := v_hier_validation_expr || format($val$
                CASE
                    WHEN NULLIF(dt.%1$I, '') IS NOT NULL AND dt.%1$I !~ '^[A-Za-z0-9_]+$'
                    THEN jsonb_build_object(%2$L, 'Invalid characters in %3$s (allowed: A-Z, a-z, 0-9, _)')
                    ELSE '{}'::jsonb
                END
            $val$,
                v_hier_type.code || '_' || v_label || '_raw',  -- %1$I column name
                v_hier_type.code || '_' || v_label || '_raw',  -- %2$L error key
                v_label                                         -- %3$s label name for message
            );

            v_label_index := v_label_index + 1;
        END LOOP;

        -- Insert hierarchical validation results
        -- This handles:
        -- 1. All-or-nothing validation
        -- 2. Character validation for each component
        -- 3. Path concatenation
        v_sql := format($hier_val$
            INSERT INTO temp_hierarchical_validation (data_row_id, type_code, error_jsonb, combined_path)
            SELECT
                dt.row_id,
                %1$L AS type_code,
                -- Error aggregation
                CASE
                    -- All-or-nothing check: if some components present but not all
                    WHEN (%2$s) AND NOT (
                        -- Check ALL components are present
                        %3$s
                    ) THEN jsonb_build_object(%4$L, 'Hierarchical identifier requires all components: ' || %5$L)
                    -- Character validation errors
                    WHEN (%2$s) THEN (%6$s)
                    ELSE '{}'::jsonb
                END AS error_jsonb,
                -- Combined path (only if all components present and valid)
                CASE
                    WHEN (%3$s) THEN %7$s
                    ELSE NULL
                END AS combined_path
            FROM public.%8$I dt
            JOIN temp_relevant_rows tr ON tr.data_row_id = dt.row_id
            WHERE (%2$s)  -- At least one component is provided
        $hier_val$,
            v_hier_type.code,              -- %1$L type code
            v_hier_allornone_check,        -- %2$s any component present check
            replace(v_hier_allornone_check, ' OR ', ' AND '),  -- %3$s all components present check
            v_hier_type.code || '_' || v_labels_array[1] || '_raw',  -- %4$L first column for error key
            array_to_string(v_labels_array, ', '),  -- %5$L labels list for error message
            v_hier_validation_expr,        -- %6$s character validation
            v_hier_concat_expr,            -- %7$s path concatenation
            v_data_table_name              -- %8$I data table name
        );

        RAISE DEBUG '[Job %] analyse_external_idents: Hierarchical validation SQL for type "%": %', p_job_id, v_hier_type.code, v_sql;
        EXECUTE v_sql;

        -- Add to unpivot SQL for hierarchical types (using the combined path)
        IF v_add_separator THEN v_unpivot_sql := v_unpivot_sql || ' UNION ALL '; END IF;
        v_unpivot_sql := v_unpivot_sql || format(
            $$SELECT
                thv.data_row_id AS row_id,
                %1$L AS source_column_name_in_data_table,
                %2$L AS ident_type_code_to_join_on,
                thv.combined_path AS ident_value,
                TRUE AS is_hierarchical
            FROM temp_hierarchical_validation thv
            WHERE thv.type_code = %2$L
              AND thv.combined_path IS NOT NULL
              AND (thv.error_jsonb IS NULL OR thv.error_jsonb = '{}'::jsonb)$$,
            v_path_col_name,    -- %1$L source column name (the path column)
            v_hier_type.code    -- %2$L type code
        );
        v_add_separator := TRUE;

        -- Update the _data table with the computed path for valid hierarchical identifiers
        v_sql := format($path_update$
            UPDATE public.%1$I dt SET
                %2$I = thv.combined_path::ltree
            FROM temp_hierarchical_validation thv
            WHERE dt.row_id = thv.data_row_id
              AND thv.type_code = %3$L
              AND thv.combined_path IS NOT NULL
              AND (thv.error_jsonb IS NULL OR thv.error_jsonb = '{}'::jsonb)
        $path_update$,
            v_data_table_name,  -- %1$I
            v_path_col_name,    -- %2$I
            v_hier_type.code    -- %3$L
        );
        RAISE DEBUG '[Job %] analyse_external_idents: Updating path column for type "%": %', p_job_id, v_hier_type.code, v_sql;
        EXECUTE v_sql;
    END LOOP;

    IF v_unpivot_sql = '' THEN
        RAISE DEBUG '[Job %] analyse_external_idents: No external ident values found in batch. Skipping further analysis.', p_job_id;
        v_sql := format($$
            UPDATE public.%1$I dt SET
                state = %2$L,
                errors = jsonb_build_object('external_idents', 'No identifier provided or mapped correctly for external_idents step'),
                operation = 'insert'::public.import_row_operation_type,
                action = %3$L,
                last_completed_priority = %4$L
            WHERE EXISTS (SELECT 1 FROM temp_relevant_rows tr WHERE tr.data_row_id = dt.row_id);
        $$, v_data_table_name, 'error', 'skip'::public.import_row_action_type, v_step.priority);
        RAISE DEBUG '[Job %] analyse_external_idents: Marking rows as error (no identifiers) with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        GET DIAGNOSTICS v_error_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_external_idents (Batch): Finished analysis for batch. Errors: % (all rows missing identifiers)', p_job_id, v_error_count;
        RETURN;
    END IF;

    -- Populate raw unpivoted idents
    v_sql := format('INSERT INTO temp_raw_unpivoted_idents (data_row_id, source_ident_code, ident_type_code, ident_value, is_hierarchical) %s', v_unpivot_sql);
    RAISE DEBUG '[Job %] analyse_external_idents: Populating temp_raw_unpivoted_idents with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Now, perform the lookup on only the unique identifiers from the batch.
    -- For regular identifiers: lookup by ident field
    -- For hierarchical identifiers: lookup by idents field (ltree)
    v_sql := format($$
        WITH distinct_idents AS (
            SELECT DISTINCT ident_type_code, ident_value, is_hierarchical
            FROM temp_raw_unpivoted_idents
        ),
        -- Pre-validate hierarchical ident values before attempting ltree cast
        distinct_idents_with_ltree AS (
            SELECT
                di.*,
                -- Only generate ltree value if it's hierarchical AND valid format
                CASE
                    WHEN di.is_hierarchical
                         AND NULLIF(di.ident_value, '') IS NOT NULL
                         AND di.ident_value ~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$'
                    THEN di.ident_value::ltree
                    ELSE NULL
                END AS ident_value_ltree
            FROM distinct_idents di
        ),
        resolved_distinct_idents AS (
            SELECT
                di.ident_type_code,
                di.ident_value,
                di.is_hierarchical,
                xit.id AS ident_type_id,
                -- For regular: lookup by ident. For hierarchical: lookup by idents
                CASE
                    WHEN di.is_hierarchical THEN xi_hier.legal_unit_id
                    ELSE xi_reg.legal_unit_id
                END AS resolved_lu_id,
                CASE
                    WHEN di.is_hierarchical THEN xi_hier.establishment_id
                    ELSE xi_reg.establishment_id
                END AS resolved_est_id,
                CASE
                    WHEN di.is_hierarchical THEN (conflicting_est_hier.legal_unit_id IS NOT NULL)
                    ELSE (conflicting_est_reg.legal_unit_id IS NOT NULL)
                END AS conflicting_est_is_formal
            FROM distinct_idents_with_ltree di
            LEFT JOIN public.external_ident_type_enabled xit ON xit.code = di.ident_type_code
            -- Regular identifier lookup
            LEFT JOIN public.external_ident xi_reg
                ON NOT di.is_hierarchical
                AND xi_reg.type_id = xit.id
                AND xi_reg.ident = di.ident_value
            LEFT JOIN public.establishment conflicting_est_reg
                ON conflicting_est_reg.id = xi_reg.establishment_id
            -- Hierarchical identifier lookup (using pre-validated ltree)
            LEFT JOIN public.external_ident xi_hier
                ON di.is_hierarchical
                AND xi_hier.type_id = xit.id
                AND di.ident_value_ltree IS NOT NULL
                AND xi_hier.idents = di.ident_value_ltree
            LEFT JOIN public.establishment conflicting_est_hier
                ON conflicting_est_hier.id = xi_hier.establishment_id
        )
        INSERT INTO temp_unpivoted_idents (data_row_id, ident_type_code, source_ident_code, ident_value, ident_type_id, resolved_lu_id, resolved_est_id, is_cross_type_conflict, conflicting_unit_jsonb, conflicting_est_is_formal, is_hierarchical)
        SELECT
            up.data_row_id,
            up.ident_type_code,
            up.source_ident_code,
            up.ident_value,
            rdi.ident_type_id,
            rdi.resolved_lu_id,
            rdi.resolved_est_id,
            CASE %1$L -- v_job_mode
                WHEN 'legal_unit' THEN (rdi.resolved_est_id IS NOT NULL)
                WHEN 'establishment_formal' THEN (rdi.resolved_lu_id IS NOT NULL OR (rdi.resolved_est_id IS NOT NULL AND NOT rdi.conflicting_est_is_formal))
                WHEN 'establishment_informal' THEN (rdi.resolved_lu_id IS NOT NULL OR (rdi.resolved_est_id IS NOT NULL AND rdi.conflicting_est_is_formal))
                ELSE FALSE
            END AS is_cross_type_conflict,
            CASE %1$L -- v_job_mode
                WHEN 'legal_unit' THEN
                    CASE WHEN rdi.resolved_est_id IS NOT NULL THEN jsonb_build_object(up.source_ident_code, up.ident_value) ELSE NULL END
                WHEN 'establishment_formal' THEN
                    CASE
                        WHEN rdi.resolved_lu_id IS NOT NULL THEN jsonb_build_object(up.source_ident_code, up.ident_value)
                        WHEN rdi.resolved_est_id IS NOT NULL AND NOT rdi.conflicting_est_is_formal THEN jsonb_build_object(up.source_ident_code, up.ident_value)
                        ELSE NULL
                    END
                WHEN 'establishment_informal' THEN
                    CASE
                        WHEN rdi.resolved_lu_id IS NOT NULL THEN jsonb_build_object(up.source_ident_code, up.ident_value)
                        WHEN rdi.resolved_est_id IS NOT NULL AND rdi.conflicting_est_is_formal THEN jsonb_build_object(up.source_ident_code, up.ident_value)
                        ELSE NULL
                    END
                ELSE NULL
            END AS conflicting_unit_jsonb,
            COALESCE(rdi.conflicting_est_is_formal, FALSE),
            up.is_hierarchical
        FROM temp_raw_unpivoted_idents up
        LEFT JOIN resolved_distinct_idents rdi
            ON up.ident_type_code = rdi.ident_type_code
            AND up.ident_value = rdi.ident_value
            AND up.is_hierarchical = rdi.is_hierarchical;
    $$, v_job_mode);
    RAISE DEBUG '[Job %] analyse_external_idents: Populating temp_unpivoted_idents with resolved data: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- FUNDAMENTAL ALGORITHM IMPROVEMENT: Index the temp table for optimal performance
    PERFORM admin.index_temp_unpivoted_idents('temp_unpivoted_idents');

    DROP TABLE temp_raw_unpivoted_idents;

    -- Step 1c: Compute Entity Signatures (EARLY)
    -- We need entity signatures early to distinguish between "duplicate rows" (error)
    -- and "multiple rows for same entity" (temporal data/valid).
    CREATE TEMP TABLE temp_entity_signatures (
        data_row_id INTEGER PRIMARY KEY,
        entity_signature JSONB
    ) ON COMMIT DROP;

    v_sql := $$
        INSERT INTO temp_entity_signatures (data_row_id, entity_signature)
        SELECT
            tr.data_row_id,
            COALESCE(
                jsonb_object_agg(tui.ident_type_code, tui.ident_value)
                FILTER (WHERE tui.ident_value IS NOT NULL),
                '{}'::jsonb
            ) as entity_signature
        FROM temp_relevant_rows tr
        LEFT JOIN temp_unpivoted_idents tui ON tui.data_row_id = tr.data_row_id
        WHERE tui.ident_type_id IS NOT NULL
        GROUP BY tr.data_row_id;
    $$;
    RAISE DEBUG '[Job %] analyse_external_idents: Computing entity signatures with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Step 1d: Detect duplicate identifiers across multiple rows
    IF to_regclass('pg_temp.temp_duplicate_idents') IS NOT NULL THEN
        DROP TABLE temp_duplicate_idents;
    END IF;
    CREATE TEMP TABLE temp_duplicate_idents (
        data_row_id INTEGER,
        source_ident_code TEXT,
        ident_type_code TEXT,
        ident_value TEXT,
        affected_row_ids INTEGER[],
        row_count INTEGER,
        PRIMARY KEY (data_row_id, source_ident_code)
    ) ON COMMIT DROP;

    -- Check for duplicate identifiers across multiple rows.
    -- When unique_units=TRUE: any duplicate ident across rows is an error (simple check).
    -- When unique_units=FALSE: only flag duplicates that resolve to *different* entities
    --   (multiple rows for the same entity are valid temporal data).
    IF v_unique_units THEN
        -- Simple: any ident appearing on more than one row is a duplicate error
        v_sql := $$
            WITH DuplicateGroups AS (
                SELECT
                    tui.ident_type_code,
                    tui.ident_value,
                    array_agg(DISTINCT tui.data_row_id ORDER BY tui.data_row_id) AS affected_row_ids,
                    COUNT(DISTINCT tui.data_row_id) AS row_count
                FROM temp_unpivoted_idents tui
                JOIN public.external_ident_type_enabled xit ON xit.id = tui.ident_type_id
                WHERE tui.ident_type_id IS NOT NULL
                  AND tui.ident_value IS NOT NULL
                  AND tui.is_cross_type_conflict IS FALSE
                GROUP BY tui.ident_type_code, tui.ident_value
                HAVING COUNT(DISTINCT tui.data_row_id) > 1
            )
        $$;
    ELSE
        -- History mode: only flag duplicates that resolve to conflicting entities
        v_sql := $$
            WITH DuplicateGroups AS (
                SELECT
                    tui.ident_type_code,
                    tui.ident_value,
                    array_agg(DISTINCT tui.data_row_id ORDER BY tui.data_row_id) AS affected_row_ids,
                    COUNT(DISTINCT tui.data_row_id) AS row_count,
                    COUNT(DISTINCT COALESCE(tui.resolved_lu_id, 0)) AS distinct_lu_count,
                    COUNT(DISTINCT COALESCE(tui.resolved_est_id, 0)) AS distinct_est_count,
                    COUNT(DISTINCT tes.entity_signature) FILTER (WHERE tui.resolved_lu_id IS NULL AND tui.resolved_est_id IS NULL) AS distinct_new_entity_signatures
                FROM temp_unpivoted_idents tui
                JOIN public.external_ident_type_enabled xit ON xit.id = tui.ident_type_id
                LEFT JOIN temp_entity_signatures tes ON tes.data_row_id = tui.data_row_id
                WHERE tui.ident_type_id IS NOT NULL
                  AND tui.ident_value IS NOT NULL
                  AND tui.is_cross_type_conflict IS FALSE
                GROUP BY tui.ident_type_code, tui.ident_value
                HAVING COUNT(DISTINCT tui.data_row_id) > 1
                   AND (
                       COUNT(DISTINCT tui.resolved_lu_id) FILTER (WHERE tui.resolved_lu_id IS NOT NULL) > 1
                       OR
                       COUNT(DISTINCT tui.resolved_est_id) FILTER (WHERE tui.resolved_est_id IS NOT NULL) > 1
                       OR
                       (COUNT(*) FILTER (WHERE tui.resolved_lu_id IS NULL AND tui.resolved_est_id IS NULL) > 0
                        AND COUNT(*) FILTER (WHERE tui.resolved_lu_id IS NOT NULL OR tui.resolved_est_id IS NOT NULL) > 0)
                       OR
                       (COUNT(DISTINCT tes.entity_signature) FILTER (WHERE tui.resolved_lu_id IS NULL AND tui.resolved_est_id IS NULL) > 1)
                   )
            )
        $$;
    END IF;

    v_sql := v_sql || $$
        INSERT INTO temp_duplicate_idents (data_row_id, source_ident_code, ident_type_code, ident_value, affected_row_ids, row_count)
        SELECT
            tui.data_row_id,
            tui.source_ident_code,
            dg.ident_type_code,
            dg.ident_value,
            dg.affected_row_ids,
            dg.row_count
        FROM DuplicateGroups dg
        JOIN temp_unpivoted_idents tui
            ON tui.ident_type_code = dg.ident_type_code
            AND tui.ident_value = dg.ident_value
            AND tui.data_row_id = ANY(dg.affected_row_ids);
    $$;
    RAISE DEBUG '[Job %] analyse_external_idents: Detecting duplicate identifiers with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Debug: Log detected duplicates
    DECLARE
        dup_rec RECORD;
        dup_count INT;
    BEGIN
        v_sql := 'SELECT COUNT(DISTINCT (ident_type_code, ident_value)) FROM temp_duplicate_idents';
        EXECUTE v_sql INTO dup_count;
        RAISE DEBUG '[Job %] analyse_external_idents: Found % duplicate identifier group(s)', p_job_id, COALESCE(dup_count, 0);

        IF dup_count > 0 THEN
            FOR dup_rec IN
                SELECT DISTINCT ON (ident_type_code, ident_value)
                    ident_type_code, ident_value, affected_row_ids, row_count
                FROM temp_duplicate_idents
                ORDER BY ident_type_code, ident_value
                LIMIT 10
            LOOP
                RAISE DEBUG '[Job %]   DUPLICATE: type=%, value=%, rows=%, count=%',
                    p_job_id, dup_rec.ident_type_code, dup_rec.ident_value,
                    dup_rec.affected_row_ids, dup_rec.row_count;
            END LOOP;
        END IF;
    END;

    -- Debug: Log contents of temp_unpivoted_idents (sample from relevant rows)
    DECLARE
        tui_rec RECORD;
    BEGIN
        RAISE DEBUG '[Job %] analyse_external_idents: Contents of temp_unpivoted_idents (sample):', p_job_id;
        FOR tui_rec IN
            SELECT tui.*
            FROM temp_unpivoted_idents AS tui
            JOIN temp_relevant_rows AS tr ON tr.data_row_id = tui.data_row_id
            ORDER BY tui.data_row_id, tui.source_ident_code
            LIMIT 50
        LOOP
            RAISE DEBUG '[Job %]   TUI: data_row_id=%, source_ident_code=%, ident_value=%, ident_type_id=%, resolved_lu_id=%, resolved_est_id=%, is_hierarchical=%',
                        p_job_id, tui_rec.data_row_id, tui_rec.source_ident_code, tui_rec.ident_value, tui_rec.ident_type_id, tui_rec.resolved_lu_id, tui_rec.resolved_est_id, tui_rec.is_hierarchical;
        END LOOP;
    END;

    -- Step 2: Identify and Aggregate Errors, Determine Operation and Action
    -- PERFORMANCE: Use explicit temp tables instead of nested CTEs to prevent
    -- PostgreSQL query planner from re-evaluating complex expressions.
    -- Each temp table is created with silent removal pattern for transaction inspection.

    -- Step 2a: Create temp_aggregated_idents - aggregates identifier data per row
    IF to_regclass('pg_temp.temp_aggregated_idents') IS NOT NULL THEN DROP TABLE temp_aggregated_idents; END IF;
    v_sql := format($$
        CREATE TEMP TABLE temp_aggregated_idents ON COMMIT DROP AS
        SELECT
            tui.data_row_id,
            COUNT(tui.ident_value) FILTER (WHERE tui.ident_value IS NOT NULL) AS num_raw_idents_with_value,
            COUNT(tui.ident_type_id) FILTER (WHERE tui.ident_value IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS num_valid_type_idents_with_value,
            array_agg(DISTINCT tui.source_ident_code) FILTER (WHERE tui.ident_value IS NOT NULL AND tui.ident_type_id IS NULL) as unknown_ident_codes,
            array_to_string(array_agg(DISTINCT tui.source_ident_code) FILTER (WHERE tui.ident_value IS NOT NULL AND tui.ident_type_id IS NULL), ', ') as unknown_ident_codes_text,
            array_agg(DISTINCT tui.source_ident_code) FILTER (WHERE tui.ident_value IS NOT NULL) as all_input_ident_codes_with_value,
            COUNT(DISTINCT tui.resolved_lu_id) FILTER (WHERE tui.resolved_lu_id IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS distinct_lu_ids,
            COUNT(DISTINCT tui.resolved_est_id) FILTER (WHERE tui.resolved_est_id IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS distinct_est_ids,
            MAX(tui.resolved_lu_id) FILTER (WHERE tui.resolved_lu_id IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS final_lu_id,
            MAX(tui.resolved_est_id) FILTER (WHERE tui.resolved_est_id IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS final_est_id,
            jsonb_object_agg(tui.ident_type_code, tui.ident_value) FILTER (WHERE tui.ident_type_id IS NOT NULL AND tui.ident_value IS NOT NULL) AS entity_signature,
            -- Pre-compute hash for fast COUNT(DISTINCT) comparisons
            md5(COALESCE(jsonb_object_agg(tui.ident_type_code, tui.ident_value ORDER BY tui.ident_type_code) FILTER (WHERE tui.ident_type_id IS NOT NULL AND tui.ident_value IS NOT NULL), '{}')::text) AS entity_signature_hash,
            -- Aggregate cross-type conflicts: key is source_ident_code, value is conflict message
            jsonb_object_agg(
                tui.source_ident_code,
                'Identifier already used by a ' ||
                CASE
                    WHEN %2$L = 'legal_unit' AND tui.resolved_est_id IS NOT NULL THEN 'Establishment'
                    WHEN %2$L = 'establishment_formal' THEN
                        CASE
                            WHEN tui.resolved_lu_id IS NOT NULL THEN 'Legal Unit'
                            WHEN tui.resolved_est_id IS NOT NULL AND NOT tui.conflicting_est_is_formal THEN 'Informal Establishment'
                            ELSE 'other conflicting unit for formal est'
                        END
                    WHEN %2$L = 'establishment_informal' THEN
                        CASE
                            WHEN tui.resolved_lu_id IS NOT NULL THEN 'Legal Unit'
                            WHEN tui.resolved_est_id IS NOT NULL AND tui.conflicting_est_is_formal THEN 'Formal Establishment'
                            ELSE 'other conflicting unit for informal est'
                        END
                    ELSE 'different unit type'
                END || ': ' || tui.conflicting_unit_jsonb::TEXT
            ) FILTER (WHERE tui.is_cross_type_conflict IS TRUE) AS cross_type_conflict_errors
        FROM temp_unpivoted_idents tui
        GROUP BY tui.data_row_id
    $$, v_data_table_name, v_job_mode);
    RAISE DEBUG '[Job %] analyse_external_idents: Creating temp_aggregated_idents: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Step 2b: Create temp_ordered_batch_entities - joins with data table and computes window functions
    IF to_regclass('pg_temp.temp_ordered_batch_entities') IS NOT NULL THEN DROP TABLE temp_ordered_batch_entities; END IF;
    v_sql := format($$
        CREATE TEMP TABLE temp_ordered_batch_entities ON COMMIT DROP AS
        WITH HierarchicalErrors AS (
            -- Aggregate hierarchical validation errors per row
            SELECT
                data_row_id,
                COALESCE(
                    jsonb_object_agg(k, v) FILTER (WHERE error_jsonb IS NOT NULL AND error_jsonb != '{}'::jsonb),
                    '{}'::jsonb
                ) AS hier_errors
            FROM temp_hierarchical_validation
            CROSS JOIN LATERAL jsonb_each_text(COALESCE(error_jsonb, '{}'::jsonb)) AS e(k, v)
            GROUP BY data_row_id
        ),
        RowChecks AS (
            SELECT
                orig.data_row_id,
                dt.valid_from,
                COALESCE(ai.num_raw_idents_with_value, 0) AS num_raw_idents_with_value,
                COALESCE(ai.num_valid_type_idents_with_value, 0) AS num_valid_type_idents_with_value,
                ai.unknown_ident_codes,
                ai.unknown_ident_codes_text,
                ai.all_input_ident_codes_with_value,
                COALESCE(ai.distinct_lu_ids, 0) AS distinct_lu_ids,
                COALESCE(ai.distinct_est_ids, 0) AS distinct_est_ids,
                ai.final_lu_id,
                ai.final_est_id,
                COALESCE(ai.entity_signature, '{}'::jsonb) AS entity_signature,
                ai.entity_signature_hash,
                ai.cross_type_conflict_errors,
                COALESCE(he.hier_errors, '{}'::jsonb) AS hier_errors,
                (SELECT array_agg(value->>'column_name') FROM jsonb_array_elements(%2$L) value WHERE value->>'purpose' = 'source_input') as all_source_input_ident_codes_for_step
            FROM temp_relevant_rows orig
            JOIN public.%1$I dt ON orig.data_row_id = dt.row_id
            LEFT JOIN temp_aggregated_idents ai ON orig.data_row_id = ai.data_row_id
            LEFT JOIN HierarchicalErrors he ON orig.data_row_id = he.data_row_id
        )
        SELECT
            rc.*,
            ROW_NUMBER() OVER (PARTITION BY rc.entity_signature ORDER BY rc.valid_from NULLS LAST, rc.data_row_id) as rn_in_batch_for_entity,
            FIRST_VALUE(rc.data_row_id) OVER (PARTITION BY rc.entity_signature ORDER BY rc.valid_from NULLS LAST, rc.data_row_id) as actual_founding_row_id
        FROM RowChecks rc
    $$, v_data_table_name, v_ident_data_cols);
    RAISE DEBUG '[Job %] analyse_external_idents: Creating temp_ordered_batch_entities: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Create indexes for efficient joins
    CREATE INDEX ON temp_ordered_batch_entities (data_row_id);
    CREATE INDEX ON temp_ordered_batch_entities (entity_signature_hash);
    CREATE INDEX ON temp_ordered_batch_entities (final_lu_id, final_est_id);

    -- Step 2c: Create temp_new_entity_duplicates - detects duplicate identifiers across different NEW entities
    IF to_regclass('pg_temp.temp_new_entity_duplicates') IS NOT NULL THEN DROP TABLE temp_new_entity_duplicates; END IF;
    CREATE TEMP TABLE temp_new_entity_duplicates (
        data_row_id INTEGER,
        source_ident_code TEXT,
        ident_type_code TEXT,
        ident_value TEXT,
        affected_row_ids INTEGER[],
        row_count INTEGER,
        PRIMARY KEY (data_row_id, source_ident_code)
    ) ON COMMIT DROP;

    v_sql := $$
        WITH NewEntityDuplicateGroups AS (
            SELECT
                tui.ident_type_code,
                tui.ident_value,
                array_agg(DISTINCT obe.data_row_id ORDER BY obe.data_row_id) AS affected_row_ids,
                COUNT(DISTINCT obe.entity_signature_hash) AS distinct_entity_count
            FROM temp_unpivoted_idents tui
            JOIN temp_ordered_batch_entities obe ON obe.data_row_id = tui.data_row_id
            WHERE tui.ident_type_id IS NOT NULL
              AND tui.ident_value IS NOT NULL
              AND tui.resolved_lu_id IS NULL
              AND tui.resolved_est_id IS NULL
              AND obe.final_lu_id IS NULL
              AND obe.final_est_id IS NULL
            GROUP BY tui.ident_type_code, tui.ident_value
            HAVING COUNT(DISTINCT obe.entity_signature_hash) > 1
        )
        INSERT INTO temp_new_entity_duplicates (data_row_id, source_ident_code, ident_type_code, ident_value, affected_row_ids, row_count)
        SELECT
            tui.data_row_id,
            tui.source_ident_code,
            nedg.ident_type_code,
            nedg.ident_value,
            nedg.affected_row_ids,
            array_length(nedg.affected_row_ids, 1) AS row_count
        FROM NewEntityDuplicateGroups nedg
        JOIN temp_unpivoted_idents tui
            ON tui.ident_type_code = nedg.ident_type_code
            AND tui.ident_value = nedg.ident_value
            AND tui.data_row_id = ANY(nedg.affected_row_ids)
    $$;
    RAISE DEBUG '[Job %] analyse_external_idents: Creating temp_new_entity_duplicates: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Step 2d: Create temp_batch_analysis - final analysis results
    IF to_regclass('pg_temp.temp_batch_analysis') IS NOT NULL THEN DROP TABLE temp_batch_analysis; END IF;
    CREATE TEMP TABLE temp_batch_analysis (
        data_row_id INTEGER PRIMARY KEY,
        error_jsonb JSONB,
        resolved_lu_id INT,
        resolved_est_id INT,
        operation public.import_row_operation_type,
        action public.import_row_action_type,
        derived_founding_row_id INTEGER
    ) ON COMMIT DROP;

    -- Step 2e: Create temp_propagated_errors with simplified CTE chain (heavy lifting done in temp tables above)
    IF to_regclass('pg_temp.temp_propagated_errors') IS NOT NULL THEN DROP TABLE temp_propagated_errors; END IF;
    v_sql := format($$
        CREATE TEMP TABLE temp_propagated_errors ON COMMIT DROP AS
        -- PERFORMANCE: Most CTEs have been moved to temp tables (Steps 2a-2c) to prevent
        -- PostgreSQL query planner from re-evaluating complex expressions.
        -- Only ExistingIdents remains as a CTE since it references temp_ordered_batch_entities.
        WITH ExistingIdents AS (
            SELECT
                de.final_lu_id,
                de.final_est_id,
                jsonb_object_agg(xit.code, COALESCE(ei.ident, ei.idents::text)) as idents
            FROM (
                SELECT DISTINCT final_lu_id, final_est_id
                FROM temp_ordered_batch_entities
                WHERE final_lu_id IS NOT NULL OR final_est_id IS NOT NULL
            ) de
            JOIN public.external_ident ei ON (ei.legal_unit_id = de.final_lu_id OR ei.establishment_id = de.final_est_id)
            JOIN public.external_ident_type_enabled xit ON ei.type_id = xit.id
            GROUP BY de.final_lu_id, de.final_est_id
        ),
        AnalysisWithOperation AS (
            SELECT
                obe.data_row_id,
                COALESCE(obe.final_lu_id + 1000000000, obe.final_est_id + 2000000000, obe.actual_founding_row_id) as actual_founding_row_id,
                obe.final_lu_id,
                obe.final_est_id,
                obe.entity_signature,
                obe.rn_in_batch_for_entity,
                (
                     SELECT jsonb_object_agg(
                        input_data.ident_code || '_raw',
                        'Input ' || obe.entity_signature::text ||
                        ' matches existing unit ' || existing.idents::text ||
                        ' but attempts to change ' || input_data.ident_code ||
                        ' from ''' || (existing.idents->>input_data.ident_code) ||
                        ''' to ''' || input_data.input_value || ''''
                    )
                    FROM (SELECT key AS ident_code, value#>>'{}' AS input_value FROM jsonb_each(obe.entity_signature)) AS input_data
                    WHERE existing.idents ? input_data.ident_code
                      AND (existing.idents->>input_data.ident_code) IS DISTINCT FROM input_data.input_value
                ) AS unstable_identifier_errors_jsonb,
                (
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'No identifier specified')
                         FROM unnest(obe.all_source_input_ident_codes_for_step) code
                         WHERE obe.num_raw_idents_with_value = 0),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'Unknown identifier type(s): ' || obe.unknown_ident_codes_text)
                         FROM unnest(obe.unknown_ident_codes) code
                         WHERE obe.num_raw_idents_with_value > 0 AND obe.num_valid_type_idents_with_value = 0),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'Provided identifiers resolve to different Legal Units')
                         FROM unnest(obe.all_input_ident_codes_with_value) code
                         WHERE obe.distinct_lu_ids > 1),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'Provided identifiers resolve to different Establishments')
                         FROM unnest(obe.all_input_ident_codes_with_value) code
                         WHERE obe.distinct_est_ids > 1),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'Identifier(s) ambiguously resolve to both a Legal Unit and an Establishment')
                         FROM unnest(obe.all_input_ident_codes_with_value) code
                         WHERE obe.final_lu_id IS NOT NULL AND obe.final_est_id IS NOT NULL AND obe.final_lu_id != obe.final_est_id),
                        '{}'::jsonb
                    ) ||
                    COALESCE(obe.cross_type_conflict_errors, '{}'::jsonb) ||
                    COALESCE(obe.hier_errors, '{}'::jsonb) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(
                            tdi.source_ident_code,
                            'Duplicate identifier: ' || tdi.ident_type_code || '=' || tdi.ident_value ||
                            ' appears in ' || tdi.row_count || ' rows: ' || array_to_string(tdi.affected_row_ids, ', ')
                         )
                         FROM temp_duplicate_idents tdi
                         WHERE tdi.data_row_id = obe.data_row_id),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(
                            ned.source_ident_code,
                            'Duplicate identifier: ' || ned.ident_type_code || '=' || ned.ident_value ||
                            ' appears in ' || ned.row_count || ' rows: ' || array_to_string(ned.affected_row_ids, ', ')
                         )
                         FROM temp_new_entity_duplicates ned
                         WHERE ned.data_row_id = obe.data_row_id),
                        '{}'::jsonb
                    )
                ) as base_error_jsonb
            FROM temp_ordered_batch_entities obe
            LEFT JOIN (SELECT DISTINCT id FROM public.legal_unit) lu ON lu.id = obe.final_lu_id
            LEFT JOIN (SELECT DISTINCT id FROM public.establishment) est ON est.id = obe.final_est_id
            -- PERFORMANCE FIX: Changed from IS NOT DISTINCT FROM to COALESCE for hash join optimization.
            -- The original IS NOT DISTINCT FROM forced nested loop joins, creating 620B row cartesian product.
            -- Using COALESCE(-1) as sentinel allows hash joins while correctly handling NULL equality.
            -- Result: ~0.7 seconds vs 37+ minutes.
            LEFT JOIN ExistingIdents existing ON COALESCE(existing.final_lu_id, -1) = COALESCE(obe.final_lu_id, -1)
                                             AND COALESCE(existing.final_est_id, -1) = COALESCE(obe.final_est_id, -1)
        ),
        -- This CTE determines the operation based on whether the entity exists in the DB and its order within the batch.
        -- Also pre-computes final_error_jsonb and row_has_error to avoid re-evaluating JSONB expressions
        -- in the window functions of PropagatedErrors CTE.
        OperationDetermination AS (
            SELECT
                awo.*,
                CASE
                    WHEN awo.final_lu_id IS NULL AND awo.final_est_id IS NULL THEN
                        CASE
                            WHEN awo.rn_in_batch_for_entity = 1 THEN 'insert'::public.import_row_operation_type
                            ELSE
                                CASE
                                    WHEN %2$L::public.import_strategy IN ('insert_or_update', 'update_only') THEN 'update'::public.import_row_operation_type
                                    ELSE 'replace'::public.import_row_operation_type
                                END
                        END
                    ELSE
                        CASE
                            WHEN %2$L::public.import_strategy IN ('insert_or_update', 'update_only') THEN 'update'::public.import_row_operation_type
                            ELSE 'replace'::public.import_row_operation_type
                        END
                END as operation,
                -- Pre-compute final_error_jsonb: simple concatenation since keys are mutually exclusive
                (COALESCE(awo.base_error_jsonb, '{}'::jsonb) || COALESCE(awo.unstable_identifier_errors_jsonb, '{}'::jsonb)) as final_error_jsonb,
                -- Pre-compute row_has_error boolean to avoid re-evaluating JSONB expression in window functions
                ((COALESCE(awo.base_error_jsonb, '{}'::jsonb) || COALESCE(awo.unstable_identifier_errors_jsonb, '{}'::jsonb)) != '{}'::jsonb) as row_has_error
            FROM AnalysisWithOperation awo
        ),
        PropagatedErrors AS (
            SELECT
                od.*,
                -- final_error_jsonb and row_has_error are pre-computed in OperationDetermination
                -- Check if any row within the same new entity has an error (uses pre-computed boolean).
                BOOL_OR(od.row_has_error)
                    OVER (PARTITION BY CASE WHEN od.final_lu_id IS NULL AND od.final_est_id IS NULL THEN od.entity_signature ELSE jsonb_build_object('data_row_id', od.data_row_id) END) as entity_has_error,
                -- Collect row_ids of rows with errors within the same new entity (uses pre-computed boolean).
                array_remove(array_agg(CASE WHEN od.row_has_error THEN od.data_row_id ELSE NULL END)
                    OVER (PARTITION BY CASE WHEN od.final_lu_id IS NULL AND od.final_est_id IS NULL THEN od.entity_signature ELSE jsonb_build_object('data_row_id', od.data_row_id) END), NULL) as entity_error_source_row_ids
            FROM OperationDetermination od
        )
        SELECT
            pe.data_row_id,
            CASE
                WHEN pe.entity_has_error AND pe.final_lu_id IS NULL AND pe.final_est_id IS NULL THEN
                    CASE
                        WHEN pe.final_error_jsonb != '{}'::jsonb THEN pe.final_error_jsonb
                        ELSE jsonb_build_object(
                                 COALESCE((SELECT value->>'column_name' FROM jsonb_array_elements(%4$L) value WHERE value->>'purpose' = 'source_input' LIMIT 1), 'propagated_error'),
                                 'An error on a related new entity row caused this row to be skipped. Source error row(s): ' || array_to_string(pe.entity_error_source_row_ids, ', ')
                             )
                    END
                -- Strategy mismatch: row operation doesn't match the required strategy.
                -- E.g. replace_only strategy but the unit doesn't exist (operation=insert),
                -- or update_only but the unit doesn't exist (operation=update not possible).
                WHEN %2$L::public.import_strategy = 'insert_only' AND pe.operation != 'insert'::public.import_row_operation_type THEN
                    pe.final_error_jsonb || jsonb_build_object('strategy_mismatch',
                        'Strategy is ' || %2$L || ' but the resolved operation is ' || pe.operation || '. The unit already exists so it cannot be inserted.')
                WHEN %2$L::public.import_strategy = 'replace_only' AND pe.operation != 'replace'::public.import_row_operation_type THEN
                    pe.final_error_jsonb || jsonb_build_object('strategy_mismatch',
                        'Strategy is ' || %2$L || ' but the resolved operation is ' || pe.operation || '. No matching unit found for the given identifiers, so it cannot be replaced.')
                WHEN %2$L::public.import_strategy = 'update_only' AND pe.operation != 'update'::public.import_row_operation_type THEN
                    pe.final_error_jsonb || jsonb_build_object('strategy_mismatch',
                        'No unit has these identifiers. This job updates only units that exist (Update only); choose Create and update to add new units.')
                ELSE pe.final_error_jsonb
            END as error_jsonb,
            pe.final_lu_id AS resolved_lu_id,
            pe.final_est_id AS resolved_est_id,
            pe.operation,
            CASE
                WHEN pe.entity_has_error THEN 'skip'::public.import_row_action_type
                WHEN %2$L::public.import_strategy = 'insert_only' AND pe.operation != 'insert'::public.import_row_operation_type THEN 'skip'::public.import_row_action_type
                WHEN %2$L::public.import_strategy = 'replace_only' AND pe.operation != 'replace'::public.import_row_operation_type THEN 'skip'::public.import_row_action_type
                WHEN %2$L::public.import_strategy = 'update_only' AND pe.operation != 'update'::public.import_row_operation_type THEN 'skip'::public.import_row_action_type
                ELSE 'use'::public.import_row_action_type
            END as action,
            pe.actual_founding_row_id AS derived_founding_row_id
        FROM PropagatedErrors pe;
    $$,
        v_data_table_name,              /* %1$I */
        v_strategy,                     /* %2$L */
        v_job_mode,                     /* %3$L */
        v_ident_data_cols               /* %4$L */
    );
    RAISE DEBUG '[Job %] analyse_external_idents: Materializing PropagatedErrors CTE: %', p_job_id, v_sql;
    EXECUTE v_sql;

    INSERT INTO temp_batch_analysis (data_row_id, error_jsonb, resolved_lu_id, resolved_est_id, operation, action, derived_founding_row_id)
    SELECT * FROM temp_propagated_errors;


    -- Step 3: Single-pass Batch Update for All Rows with dynamically constructed SET clause
    -- FIX: Set state='error' when action='skip' to maintain consistency with CHECK constraint.
    -- Previously, state was only set to 'error' when there were actual errors, but action='skip'
    -- can also occur due to strategy mismatch (e.g., update_only but row is insert).
    v_set_clause := format($$
        state = CASE
            WHEN ru.error_jsonb IS NOT NULL AND ru.error_jsonb != '{}'::jsonb THEN 'error'::public.import_data_state
            WHEN ru.action = 'skip'::public.import_row_action_type THEN 'error'::public.import_data_state
            ELSE 'analysing'::public.import_data_state
        END,
        errors = CASE WHEN ru.error_jsonb IS NOT NULL AND ru.error_jsonb != '{}'::jsonb THEN dt.errors || ru.error_jsonb ELSE dt.errors - %1$L::TEXT[] END,
        action = CASE
            WHEN dt.action = 'skip'::public.import_row_action_type THEN 'skip'::public.import_row_action_type
            ELSE ru.action
        END,
        operation = ru.operation,
        founding_row_id = ru.derived_founding_row_id,
        last_completed_priority = %2$L
    $$, v_error_keys_to_clear_arr, v_step.priority);

    IF v_has_lu_id_col THEN
        v_set_clause := v_set_clause || format(', legal_unit_id = CASE WHEN ru.error_jsonb IS NOT NULL AND ru.error_jsonb != ''{}''::jsonb THEN NULL ELSE ru.resolved_lu_id END');
    END IF;

    IF v_has_est_id_col THEN
        v_set_clause := v_set_clause || format(', establishment_id = CASE WHEN ru.error_jsonb IS NOT NULL AND ru.error_jsonb != ''{}''::jsonb THEN NULL ELSE ru.resolved_est_id END');
    END IF;

    v_sql := format($$
        UPDATE public.%1$I dt SET
            %2$s -- Dynamic SET clause
        FROM temp_batch_analysis ru
        WHERE dt.row_id = ru.data_row_id
          AND EXISTS (SELECT 1 FROM temp_relevant_rows tr WHERE tr.data_row_id = dt.row_id);
    $$, v_data_table_name, v_set_clause);
    RAISE DEBUG '[Job %] analyse_external_idents: Updating all rows in a single pass: %', p_job_id, v_sql;
    EXECUTE v_sql;
    GET DIAGNOSTICS v_update_count = ROW_COUNT;

    -- Recalculate v_error_count for final logging
    v_sql := format($$SELECT COUNT(*) FROM public.%1$I WHERE (errors ?| %2$L::text[]) AND EXISTS (SELECT 1 FROM temp_relevant_rows tr WHERE tr.data_row_id = row_id)$$,
                   v_data_table_name, v_error_keys_to_clear_arr);
    RAISE DEBUG '[Job %] analyse_external_idents: Recalculating error count with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_error_count;
    RAISE DEBUG '[Job %] analyse_external_idents: Updated % total rows. Current estimated errors for this step: %', p_job_id, v_update_count, v_error_count;

    -- Unconditionally advance priority for all rows that have not yet passed this step to ensure progress.
    v_sql := format($$
        UPDATE public.%1$I dt SET
            last_completed_priority = %2$L
        WHERE dt.last_completed_priority < %2$L;
    $$, v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
    RAISE DEBUG '[Job %] analyse_external_idents: Unconditionally advancing priority for all applicable rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;
    GET DIAGNOSTICS v_skipped_update_count = ROW_COUNT;
    RAISE DEBUG '[Job %] analyse_external_idents: Advanced last_completed_priority for % total applicable rows.', p_job_id, v_skipped_update_count;

    RAISE DEBUG '[Job %] analyse_external_idents (Batch): Finished analysis for batch. Total errors in batch: %', p_job_id, v_error_count;
EXCEPTION WHEN OTHERS THEN
    RAISE WARNING '[Job %] analyse_external_idents: Error during analysis: %', p_job_id, SQLERRM;
    -- Mark the job itself as failed
    UPDATE public.import_job
    SET error = jsonb_build_object('analyse_external_idents_error', SQLERRM)::TEXT,
        state = 'failed'
    WHERE id = p_job_id;
    RAISE DEBUG '[Job %] analyse_external_idents: Marked job as failed due to error: %', p_job_id, SQLERRM;
    -- Don't re-raise - job is marked as failed
END;
$procedure$
;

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

    -- What the job's strategy requires of a file, per step (import_data_column.file_requires):
    -- a step is missing when the header has none of the source columns that meet it.
    v_inserting := v_job.strategy IN ('insert_only', 'insert_or_update', 'insert_or_replace');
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
                              THEN 'Add the columns to the file, or, to change only units that exist, choose Update only under Advanced on the upload page.'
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

CREATE OR REPLACE FUNCTION admin.import_job_derive()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    definition public.import_definition;
    v_snapshot JSONB;
BEGIN
    SELECT * INTO definition
    FROM public.import_definition
    WHERE id = NEW.definition_id;

    -- Check if definition exists and is marked as valid
    IF NOT FOUND OR NOT definition.valid THEN
        RAISE EXCEPTION 'Cannot create import job: Import definition % (%) is not valid. Error: %',
            NEW.definition_id, COALESCE(definition.name, 'N/A'), COALESCE(definition.validation_error, 'Definition not found or not marked valid');
    END IF;

    -- Validate time_frame_ident if provided on the job
    IF NEW.time_frame_ident IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.time_frame WHERE ident = NEW.time_frame_ident) THEN
        RAISE EXCEPTION 'Cannot create import job: time frame % does not exist (public.time_frame).', NEW.time_frame_ident;
    END IF;

    IF NEW.slug IS NULL THEN
        NEW.slug := format('import_job_%s', NEW.id);
    END IF;

    NEW.upload_table_name := format('%I', NEW.slug || '_upload');
    NEW.data_table_name := format('%I', NEW.slug || '_data');

    -- Populate the definition_snapshot JSONB with explicit keys matching table names
    SELECT jsonb_build_object(
        'import_definition', (SELECT row_to_json(d) FROM public.import_definition d WHERE d.id = NEW.definition_id),
        'import_step_list', (SELECT jsonb_agg(row_to_json(s) ORDER BY s.priority) FROM public.import_step s JOIN public.import_definition_step ds_link ON s.id = ds_link.step_id WHERE ds_link.definition_id = NEW.definition_id),
        'import_data_column_list', (
            SELECT jsonb_agg(row_to_json(dc) ORDER BY s_link.priority, dc.priority, dc.column_name)
            FROM public.import_data_column dc
            JOIN public.import_step s_link ON dc.step_id = s_link.id
            JOIN public.import_definition_step ds_link ON s_link.id = ds_link.step_id
            WHERE ds_link.definition_id = NEW.definition_id
        ),
        'import_source_column_list', (SELECT jsonb_agg(row_to_json(sc_list) ORDER BY sc_list.priority) FROM public.import_source_column sc_list WHERE sc_list.definition_id = NEW.definition_id),
        'import_mapping_list', (
            SELECT jsonb_agg(
                jsonb_build_object(
                    'mapping', row_to_json(m_map),
                    'source_column', row_to_json(sc_map),
                    'target_data_column', row_to_json(dc_map)
                ) ORDER BY s_link.priority, dc_map.priority, dc_map.column_name, m_map.id
            )
            FROM public.import_mapping m_map
            LEFT JOIN public.import_source_column sc_map ON m_map.source_column_id = sc_map.id AND sc_map.definition_id = m_map.definition_id -- Ensure source_column is for the same definition
            JOIN public.import_data_column dc_map ON m_map.target_data_column_id = dc_map.id
            JOIN public.import_step s_link ON dc_map.step_id = s_link.id
            JOIN public.import_definition_step ds_map_link ON s_link.id = ds_map_link.step_id AND ds_map_link.definition_id = m_map.definition_id -- Ensure data_column's step is linked to this definition
            WHERE m_map.definition_id = NEW.definition_id
        )
    ) INTO v_snapshot;

    IF v_snapshot IS NULL OR NOT (
        v_snapshot ? 'import_definition' AND
        v_snapshot ? 'import_step_list' AND
        v_snapshot ? 'import_data_column_list' AND
        v_snapshot ? 'import_source_column_list' AND
        v_snapshot ? 'import_mapping_list'
    ) THEN
         RAISE EXCEPTION 'Failed to generate a complete definition snapshot for definition_id %. It is missing one or more required keys: import_definition, import_step_list, import_data_column_list, import_source_column_list, import_mapping_list.', NEW.definition_id;
    END IF;

    -- Validate and set default validity dates based on the definition's declarative valid_time_from
    IF definition.valid_time_from = 'job_provided' THEN
        -- Case A: The definition requires job-level dates. The user must provide EITHER a time_frame_ident OR explicit dates, but not both.
        IF NEW.time_frame_ident IS NOT NULL AND (NEW.default_valid_from IS NOT NULL OR NEW.default_valid_to IS NOT NULL) THEN
            RAISE EXCEPTION 'Cannot specify both a time_frame_ident and explicit default_valid_from/to dates for a job with definition %.', definition.name;
        END IF;
        IF NEW.time_frame_ident IS NULL AND (NEW.default_valid_from IS NULL OR NEW.default_valid_to IS NULL) THEN
            RAISE EXCEPTION 'Must specify either a time_frame_ident or explicit default_valid_from/to dates for a job with definition %.', definition.name;
        END IF;

        -- If time_frame_ident is provided, derive the default dates.
        IF NEW.time_frame_ident IS NOT NULL THEN
            SELECT tf.valid_from, tf.valid_to
            INTO NEW.default_valid_from, NEW.default_valid_to
            FROM public.time_frame tf
            WHERE tf.ident = NEW.time_frame_ident;

            SELECT v_snapshot || jsonb_build_object('time_frame', row_to_json(tf))
            INTO v_snapshot
            FROM public.time_frame tf WHERE tf.ident = NEW.time_frame_ident;
        END IF;

    ELSIF definition.valid_time_from = 'source_columns' THEN
        IF NEW.time_frame_ident IS NOT NULL THEN
            RAISE EXCEPTION 'Cannot specify a time_frame_ident for an import job when its definition (%) has valid_time_from="source_columns".', definition.name;
        END IF;
        IF NEW.default_valid_from IS NOT NULL OR NEW.default_valid_to IS NOT NULL THEN
            RAISE EXCEPTION 'Cannot specify default_valid_from/to for an import job when its definition (%) has valid_time_from="source_columns".', definition.name;
        END IF;
    END IF;

    -- Resolve unique_units: job override > definition default
    IF NEW.unique_units IS NULL THEN
        NEW.unique_units := COALESCE(
            definition.unique_units,
            (definition.valid_time_from = 'job_provided')
        );
    END IF;

    -- Validate: prevent job_provided + unique_units=FALSE
    IF definition.valid_time_from = 'job_provided' AND NEW.unique_units = FALSE THEN
        RAISE EXCEPTION 'Cannot set unique_units=FALSE for a job_provided import (definition %). All rows share the same time period, so duplicate units are nonsensical.', definition.name;
    END IF;

    -- The job's data source fills every row whose file gives none (bsxvn7, admin.import_job_prepare),
    -- so a job takes its definition's data source only when it is in use here: a definition shipped
    -- with a data source the installation has replaced (data_source_custom disables the shipped ones)
    -- gives no data source, rather than one every row would be warned about.
    IF NEW.default_data_source_code IS NULL AND definition.data_source_id IS NOT NULL THEN
        SELECT ds.code
        INTO NEW.default_data_source_code
        FROM public.data_source_enabled AS ds
        WHERE ds.id = definition.data_source_id;
    END IF;

    -- dbmsxy: what an empty cell does is the definition's answer unless the job states its own.
    NEW.empty_cells := COALESCE(NEW.empty_cells, definition.empty_cells);
    -- And which units it may touch, the definition's unless the job chooses (owner 2026-12-02 13:44).
    NEW.strategy := COALESCE(NEW.strategy, definition.strategy);

    -- Set the user_id from the current authenticated user
    IF NEW.user_id IS NULL THEN
        NEW.user_id := auth.uid();
    END IF;

    -- Set expires_at based on created_at and definition's retention period
    NEW.expires_at := NEW.created_at + COALESCE(definition.default_retention_period, '18 months'::INTERVAL);

    -- Pre-calculate max priorities from the snapshot for weighted progress calculation
    SELECT MAX((s->>'priority')::int)
    INTO NEW.max_analysis_priority
    FROM jsonb_array_elements(v_snapshot->'import_step_list') s
    WHERE s->>'analyse_procedure' IS NOT NULL;


    NEW.definition_snapshot := v_snapshot;
    RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.import_job_clone_settings(p_source_job_id integer, p_slug text DEFAULT NULL::text, p_review import_review_mode DEFAULT NULL::import_review_mode)
 RETURNS import_job
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_source_job public.import_job;
    v_new_job public.import_job;
BEGIN
    SELECT * INTO v_source_job FROM public.import_job WHERE id = p_source_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Source import job with ID % not found.', p_source_job_id;
    END IF;

    -- The settings of the source, as a new job: admin.import_job_derive (BEFORE INSERT) gives it a
    -- slug when none is given, its tables, the definition snapshot, the current user and its expiry.
    -- A job dated by its time frame takes the frame again, so its dates follow the frame as it is now.
    INSERT INTO public.import_job (
        slug, description, note, time_frame_ident, default_valid_from, default_valid_to,
        default_data_source_code, analysis_batch_size, processing_batch_size, review,
        edit_comment, definition_id, empty_cells, strategy
    ) VALUES (
        p_slug,
        'Clone of job #' || v_source_job.id || ': ' || COALESCE(v_source_job.description, ''),
        v_source_job.note,
        v_source_job.time_frame_ident,
        CASE WHEN v_source_job.time_frame_ident IS NOT NULL THEN NULL ELSE v_source_job.default_valid_from END,
        CASE WHEN v_source_job.time_frame_ident IS NOT NULL THEN NULL ELSE v_source_job.default_valid_to END,
        -- The data source only while it is in use here: a job's data source fills every row whose
        -- file gives none, so a disabled one would be warned about on every row.
        (SELECT ds.code FROM public.data_source_enabled AS ds WHERE ds.code = v_source_job.default_data_source_code),
        v_source_job.analysis_batch_size,
        v_source_job.processing_batch_size,
        COALESCE(p_review, v_source_job.review),
        v_source_job.edit_comment,
        v_source_job.definition_id,
        v_source_job.empty_cells,
        v_source_job.strategy
    ) RETURNING * INTO v_new_job;
    RETURN v_new_job;
END;
$function$
;

COMMENT ON FUNCTION public.import_job_clone_settings(integer, text, public.import_review_mode) IS
'A new import job with every setting of the source job: definition, description (''Clone of job #N: ...''), note, time frame or dates, data source (while it is enabled), batch sizes, review mode (p_review, else the source''s), edit comment, empty cells and which units it may touch (strategy). It has no rows and waits for an upload. The one list of what a clone carries; public.import_job_clone_settings_and_upload adds the source''s upload. The command palette''s "Clone settings…" calls it.';

END;
