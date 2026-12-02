BEGIN;

ALTER TYPE public.import_strategy RENAME TO import_strategy_without_replace;
CREATE TYPE public.import_strategy AS ENUM ('insert_or_replace', 'insert_only', 'replace_only', 'insert_or_update', 'update_only');
COMMENT ON TYPE public.import_strategy IS
'Defines the strategy when inserting data into the final target table(s):
- insert_or_replace: Insert new rows, or replace existing rows (temporal data is handled by replacing overlapping periods).
- insert_only: Only insert new rows, skip or error on existing rows.
- replace_only: Only replace existing rows, skip rows that do not already exist.
- insert_or_update: Insert new rows, or update existing rows with non-null values from source, handling temporal aspects by splitting/adjusting eras.
- update_only: Only update existing rows, skip or error on new rows.';

ALTER TYPE public.import_row_operation_type RENAME TO import_row_operation_type_without_replace;
CREATE TYPE public.import_row_operation_type AS ENUM ('insert', 'replace', 'update');
COMMENT ON TYPE public.import_row_operation_type IS
'Specifies the intended high-level operation for an import data row after initial analysis of identifiers:
- insert: No existing unit found; a new record is intended.
- replace: An existing unit was found, and the strategy implies a replacement-style modification.
- update: An existing unit was found, and the strategy implies an update-style modification.';

DROP TRIGGER import_job_strategy_fixed ON public.import_job;
DROP TRIGGER trg_validate_import_definition_after_change ON public.import_definition;
ALTER TABLE public.import_definition ALTER COLUMN strategy DROP DEFAULT;
DO $convert_columns$
DECLARE
    c record;
BEGIN
    FOR c IN
        SELECT a.attrelid::regclass AS rel, a.attname, a.atttypid::regtype::text AS old_type
          FROM pg_catalog.pg_attribute AS a
         WHERE a.atttypid IN ('public.import_strategy_without_replace'::regtype, 'public.import_row_operation_type_without_replace'::regtype)
           AND a.attnum > 0 AND NOT a.attisdropped
         ORDER BY a.attrelid::regclass::text, a.attname
    LOOP
        EXECUTE format($$ALTER TABLE %1$s ALTER COLUMN %2$I TYPE %3$s USING %2$I::text::%3$s$$,
            c.rel /* %1$s */, c.attname /* %2$I */,
            CASE WHEN c.old_type LIKE '%import_strategy%' THEN 'public.import_strategy' ELSE 'public.import_row_operation_type' END /* %3$s */);
    END LOOP;
END;
$convert_columns$;
ALTER TABLE public.import_definition ALTER COLUMN strategy SET DEFAULT 'insert_or_replace';
CREATE TRIGGER import_job_strategy_fixed BEFORE UPDATE OF strategy ON public.import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_strategy_fixed();
CREATE TRIGGER trg_validate_import_definition_after_change AFTER INSERT OR DELETE OR UPDATE OF slug, data_source_id, strategy, mode, valid_time_from, default_retention_period, unique_units ON public.import_definition FOR EACH ROW EXECUTE FUNCTION admin.trigger_validate_import_definition();
COMMENT ON COLUMN public.import_definition.strategy IS
'Defines the strategy (insert_or_replace, insert_only, replace_only, insert_or_update, update_only) for the final insertion step.';
DROP TYPE public.import_strategy_without_replace;
DROP TYPE public.import_row_operation_type_without_replace;

-- The shipped Unit Stats Update definitions were replace_only.
UPDATE public.import_definition SET strategy = 'replace_only'
 WHERE slug IN ('generic_unit_stats_update_job_provided', 'generic_unit_stats_update_source_dates');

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

CREATE OR REPLACE PROCEDURE import.analyse_enterprise_link_for_establishment(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_update_count INT;
    v_job_mode public.import_mode;
    v_external_ident_source_columns TEXT[];
    error_message TEXT;
BEGIN
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    v_job_mode := (v_job.definition_snapshot->'import_definition'->>'mode')::public.import_mode;

    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] Step % not found in snapshot', p_job_id, p_step_code; END IF;

    BEGIN
        -- This analysis is only for informal establishments. Other modes do nothing but advance priority.
        IF v_job_mode = 'establishment_informal' THEN
            -- Get the list of external identifier source columns to correctly associate errors.
            SELECT array_agg(idc_elem.value->>'column_name') INTO v_external_ident_source_columns
            FROM jsonb_array_elements(v_job.definition_snapshot->'import_data_column_list') AS idc_elem
            JOIN jsonb_array_elements(v_job.definition_snapshot->'import_step_list') AS step_elem
                ON (step_elem.value->>'code') = 'external_idents' AND (idc_elem.value->>'step_id')::int = (step_elem.value->>'id')::int
            WHERE idc_elem.value->>'purpose' = 'source_input';

            -- For 'replace' or 'update' actions, validate that the existing establishment is informal and has an enterprise link.
            -- This step is crucial to ensure that when a new historical slice is created for an existing establishment,
            -- it correctly inherits the enterprise_id, preventing a check constraint violation in the 'process_establishment' step.
            v_sql := format($$
                WITH validation AS (
                    SELECT
                        dt.row_id,
                        est.id as found_est_id,
                        est.enterprise_id AS existing_enterprise_id,
                        est.primary_for_enterprise AS existing_primary_for_enterprise
                    FROM public.%1$I dt
                    LEFT JOIN public.establishment est ON dt.establishment_id = est.id
                    WHERE dt.batch_seq = $1
                      AND dt.operation IN ('replace', 'update')
                      AND dt.establishment_id IS NOT NULL -- This check should only apply to establishments that existed before this job.
                      AND dt.action IS DISTINCT FROM 'skip'
                )
                UPDATE public.%1$I dt SET
                    enterprise_id = v.existing_enterprise_id,
                    primary_for_enterprise = v.existing_primary_for_enterprise,
                    state = CASE
                        WHEN v.found_est_id IS NULL THEN 'error'::public.import_data_state
                        WHEN v.existing_enterprise_id IS NULL THEN 'error'::public.import_data_state
                        ELSE dt.state
                    END,
                    action = CASE
                        WHEN v.found_est_id IS NULL OR v.existing_enterprise_id IS NULL THEN 'skip'::public.import_row_action_type
                        ELSE dt.action
                    END,
                    errors = dt.errors || CASE
                        WHEN v.found_est_id IS NULL THEN (SELECT jsonb_object_agg(col, 'Informal establishment for "replace" or "update" not found.') FROM unnest(%2$L::TEXT[]) col)
                        WHEN v.existing_enterprise_id IS NULL THEN (SELECT jsonb_object_agg(col, 'Informal establishment for "replace" or "update" is not linked to an enterprise.') FROM unnest(%2$L::TEXT[]) col)
                        ELSE '{}'::jsonb
                    END
                FROM validation v
                WHERE dt.row_id = v.row_id;
            $$, v_data_table_name, v_external_ident_source_columns);
            RAISE DEBUG '[Job %] analyse_enterprise_link_for_establishment (batch_seq=%): Validating "replace" and "update" rows for informal establishments.', p_job_id, p_batch_seq;
            EXECUTE v_sql USING p_batch_seq;
        END IF;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
        RAISE WARNING '[Job %] analyse_enterprise_link_for_establishment: Error during analysis: %', p_job_id, error_message;
        UPDATE public.import_job
        SET error = jsonb_build_object('analyse_enterprise_link_for_establishment_error', error_message), state = 'finished'
        WHERE id = p_job_id;
        RAISE;
    END;

    -- Always advance priority for all rows in the batch to prevent loops.
    v_sql := format('UPDATE public.%I dt SET last_completed_priority = %s WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %s', v_data_table_name, v_step.priority, v_step.priority);
    RAISE DEBUG '[Job %] analyse_enterprise_link_for_establishment (batch_seq=%): Advancing priority for all rows with SQL: %', p_job_id, p_batch_seq, v_sql;
    EXECUTE v_sql USING p_batch_seq;
    GET DIAGNOSTICS v_update_count = ROW_COUNT;

    RAISE DEBUG '[Job %] analyse_enterprise_link_for_establishment (batch_seq=%): Finished analysis. Updated priority for % rows.', p_job_id, p_batch_seq, v_update_count;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_enterprise_link_for_legal_unit(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_update_count INT := 0;
    v_processed_non_skip_count INT := 0; -- To track rows handled by the first main update
    v_skipped_update_count INT := 0;
    v_error_count INT := 0;
    v_job_mode public.import_mode;
    error_message TEXT;
    v_error_keys_to_clear_arr TEXT[] := ARRAY['enterprise_link_for_legal_unit'];
    v_external_ident_source_column_names_json JSONB;
    v_external_ident_source_columns TEXT[];
    v_current_lu_data_row RECORD;
    v_existing_lu_record RECORD;
    v_resolved_enterprise_id INT;
    v_resolved_primary_for_enterprise BOOLEAN;
BEGIN
    RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    v_job_mode := (v_job.definition_snapshot->'import_definition'->>'mode')::public.import_mode;

    -- Find the step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'enterprise_link_for_legal_unit';
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] enterprise_link_for_legal_unit step not found in snapshot', p_job_id; END IF;

    IF v_job_mode != 'legal_unit' THEN
        RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Skipping, job mode is %, not ''legal_unit''.', p_job_id, v_job_mode;
        v_sql := format($$UPDATE public.%1$I dt SET last_completed_priority = %2$L WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L$$, 
                       v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
        RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Advancing priority for skipped (wrong mode) batch with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        RETURN;
    END IF;

    -- Determine relevant source column names for external identifiers from the definition snapshot
    SELECT COALESCE(jsonb_agg(idc_elem.value->>'column_name'), '[]'::jsonb)
    INTO v_external_ident_source_column_names_json
    FROM jsonb_array_elements(v_job.definition_snapshot->'import_data_column_list') AS idc_elem
    JOIN jsonb_array_elements(v_job.definition_snapshot->'import_step_list') AS step_elem
      ON (step_elem.value->>'code') = 'external_idents' AND (idc_elem.value->>'step_id')::INT = (step_elem.value->>'id')::INT
    WHERE idc_elem.value->>'purpose' = 'source_input';

    SELECT ARRAY(SELECT jsonb_array_elements_text(v_external_ident_source_column_names_json))
    INTO v_external_ident_source_columns;

    IF array_length(v_external_ident_source_columns, 1) IS NULL OR array_length(v_external_ident_source_columns, 1) = 0 THEN
        -- Fallback if no specific columns are found (should be rare for jobs with external_idents)
        v_external_ident_source_columns := ARRAY['unknown_identifier_source'];
        RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: No source_input columns found for external_idents step. Falling back to: %', p_job_id, v_external_ident_source_columns;
    ELSE
        RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Identified external_idents source_input columns: %', p_job_id, v_external_ident_source_columns;
    END IF;

    -- Create a temporary table to hold analysis results for 'replace' actions
    IF to_regclass('pg_temp.temp_enterprise_analysis_results') IS NOT NULL THEN DROP TABLE temp_enterprise_analysis_results; END IF;
    CREATE TEMP TABLE temp_enterprise_analysis_results (
        row_id INTEGER PRIMARY KEY,
        resolved_enterprise_id INT,
        resolved_primary_for_enterprise BOOLEAN,
        is_error BOOLEAN DEFAULT FALSE,
        error_details JSONB DEFAULT NULL
    ) ON COMMIT DROP;

    -- Populate the temp table for 'replace' actions.
    -- This handles potential fan-out if dt.legal_unit_id is a conceptual ID that maps to multiple
    -- temporal slices in public.legal_unit. It selects the latest temporally overlapping slice.
    v_sql := format($$
        WITH
        BatchLUs AS (
            -- This procedure should not depend on the `operation` column.
            -- An action of 'use' on a row with a non-null legal_unit_id implies
            -- that the operation is either 'replace' or 'update'.
            SELECT dt.row_id, dt.legal_unit_id
            FROM public.%1$I dt
            WHERE dt.batch_seq = $1
              AND dt.action = 'use' AND dt.legal_unit_id IS NOT NULL
        ),
        DistinctLUIDs AS (
            SELECT DISTINCT legal_unit_id FROM BatchLUs
        ),
        LatestSlices AS (
            SELECT DISTINCT ON (id)
                id AS ref_lu_id_check,
                enterprise_id,
                COALESCE(primary_for_enterprise, FALSE) AS primary_for_enterprise_resolved
            FROM public.legal_unit
            WHERE id IN (SELECT legal_unit_id FROM DistinctLUIDs)
            ORDER BY id, valid_from DESC, valid_until DESC
        )
        INSERT INTO temp_enterprise_analysis_results (row_id, resolved_enterprise_id, resolved_primary_for_enterprise, is_error, error_details)
        SELECT
            dt.row_id,
            olu.enterprise_id,
            olu.primary_for_enterprise_resolved,
            CASE
                WHEN dt.legal_unit_id IS NOT NULL AND olu.ref_lu_id_check IS NULL THEN TRUE
                ELSE FALSE
            END AS is_error,
            CASE
                WHEN dt.legal_unit_id IS NOT NULL AND olu.ref_lu_id_check IS NULL THEN
                    (SELECT jsonb_object_agg(col_name, jsonb_build_object(
                        'error_code', 'LU_DATA_MISSING_FOR_ID',
                        'message', 'Legal Unit was identified by an external identifier (resolving to internal ID ' || dt.legal_unit_id::TEXT || '), but no corresponding data row was found in public.legal_unit using this internal ID.',
                        'internal_lu_id', dt.legal_unit_id
                    )) FROM unnest($2) AS col_name)
                ELSE NULL
            END AS error_details
        FROM BatchLUs dt
        LEFT JOIN LatestSlices olu ON dt.legal_unit_id = olu.ref_lu_id_check;
    $$, v_data_table_name /* %1$I */);

    RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Populating temp_enterprise_analysis_results for "replace" actions (using placeholder for batch_seq and external_ident_cols): %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq, v_external_ident_source_columns; -- Pass parameters via USING clause
    GET DIAGNOSTICS v_update_count = ROW_COUNT; -- Count of rows inserted into temp table
    RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Populated % rows into temp_enterprise_analysis_results.', p_job_id, v_update_count;

    BEGIN
        -- Update the main data table from the temp table results
        v_sql := format($$
            UPDATE public.%1$I dt SET
                enterprise_id = tear.resolved_enterprise_id,
                primary_for_enterprise = tear.resolved_primary_for_enterprise,
                state = CASE WHEN tear.is_error THEN 'error'::public.import_data_state ELSE 'analysing'::public.import_data_state END,
                errors = CASE
                            WHEN tear.is_error THEN dt.errors || tear.error_details
                            ELSE dt.errors - %2$L::TEXT[]
                        END,
                last_completed_priority = %3$L
            FROM temp_enterprise_analysis_results tear
            WHERE dt.row_id = tear.row_id;
        $$, v_data_table_name /* %1$I */, v_error_keys_to_clear_arr /* %2$L */, v_step.priority /* %3$L */);

        RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Updating _data table from temp_enterprise_analysis_results: %', p_job_id, v_sql;
        EXECUTE v_sql;
        GET DIAGNOSTICS v_processed_non_skip_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Updated % rows in _data table from temp table.', p_job_id, v_processed_non_skip_count;

        -- Update priority for rows not processed by the temp table logic
        -- This includes 'insert' and 'replace' rows where legal_unit_id was NULL. Skipped rows are not touched.
        -- These rows are considered successful for this step's analysis phase.
        v_sql := format($$
            UPDATE public.%1$I dt SET
                last_completed_priority = %2$L,
                state = 'analysing'::public.import_data_state,
                errors = dt.errors - %3$L::TEXT[] -- Clear this step's error if not an error from this step
            WHERE dt.batch_seq = $1
              AND dt.action IS DISTINCT FROM 'skip'
              AND NOT EXISTS (SELECT 1 FROM temp_enterprise_analysis_results tear WHERE tear.row_id = dt.row_id);
        $$,
            v_data_table_name /* %1$I */, v_step.priority /* %2$L */,
            v_error_keys_to_clear_arr /* %3$L */
        );

        RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Updating LCP for remaining rows: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Updated LCP for % remaining rows (insert/skip/unmatched_replace).', p_job_id, v_update_count;
        v_update_count := v_processed_non_skip_count + v_update_count; -- Total rows touched by logic in this procedure for this batch

    EXCEPTION WHEN OTHERS THEN
        error_message := SQLERRM;
        RAISE WARNING '[Job %] analyse_enterprise_link_for_legal_unit: Error during batch update: %', p_job_id, replace(error_message, '%', '%%');
        UPDATE public.import_job
        SET error = jsonb_build_object('analyse_enterprise_link_for_legal_unit_error', error_message),
            state = 'finished'
        WHERE id = p_job_id;
        RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit: Marked job as failed due to error: %', p_job_id, replace(error_message, '%', '%%');
        
        RAISE;
    END;

    -- Propagate errors to all rows of a new entity if one fails (best-effort)
    BEGIN
        CALL import.propagate_fatal_error_to_entity_batch(p_job_id, v_data_table_name, p_batch_seq, v_error_keys_to_clear_arr, 'analyse_enterprise_link_for_legal_unit');
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_enterprise_link_for_legal_unit: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    -- Unconditionally advance priority for all rows in batch to ensure progress
    v_sql := format('UPDATE public.%1$I dt SET last_completed_priority = %2$L WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L',
                   v_data_table_name, v_step.priority);
    RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit (Batch): Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;

    -- Debugging: Log state of enterprise_id for the batch after this step.
    IF current_setting('client_min_messages') = 'debug' THEN
        DECLARE r RECORD;
        BEGIN
            v_sql := format('SELECT dt.row_id, dt.legal_unit_id, dt.enterprise_id FROM public.%s dt WHERE dt.batch_seq = $1 ORDER BY dt.row_id', v_data_table_name);
            FOR r IN EXECUTE v_sql USING p_batch_seq LOOP
                RAISE DEBUG '[Job %][Row %] analyse_enterprise_link_for_legal_unit AFTER: lu_id=%, ent_id=%', p_job_id, r.row_id, r.legal_unit_id, r.enterprise_id;
            END LOOP;
        END;
    END IF;

    RAISE DEBUG '[Job %] analyse_enterprise_link_for_legal_unit (Batch): Finished analysis successfully.', p_job_id;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.process_enterprise_link_for_establishment(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_update_count INT := 0;
    v_created_enterprise_count INT := 0;
    error_message TEXT;
    rec_new_est RECORD;
    new_enterprise_id INT;
    v_job_mode public.import_mode;
BEGIN
    RAISE DEBUG '[Job %] process_enterprise_link_for_establishment (batch_seq=%): Starting operation', p_job_id, p_batch_seq;

    -- Get job details
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    v_job_mode := (v_job.definition_snapshot->'import_definition'->>'mode')::public.import_mode;

    -- Find the step details from the snapshot first
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'enterprise_link_for_establishment';
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] enterprise_link_for_establishment step not found in snapshot', p_job_id; END IF;

    IF v_job_mode != 'establishment_informal' THEN
        RAISE DEBUG '[Job %] process_enterprise_link_for_establishment: Skipping, job mode is %, not ''establishment_informal''. No action needed.', p_job_id, v_job_mode;
        RETURN;
    END IF;

    -- Step 1: Identify rows needing enterprise creation (new standalone ESTs, action = 'insert')
    IF to_regclass('pg_temp.temp_new_est_for_enterprise_creation') IS NOT NULL THEN DROP TABLE temp_new_est_for_enterprise_creation; END IF;
    CREATE TEMP TABLE temp_new_est_for_enterprise_creation (
        data_row_id INTEGER PRIMARY KEY, -- This will be the founding_row_id for the new EST entity
        edit_by_user_id INT,
        edit_at TIMESTAMPTZ,
        edit_comment TEXT
    ) ON COMMIT DROP;

    v_sql := format($$
        INSERT INTO temp_new_est_for_enterprise_creation (data_row_id, edit_by_user_id, edit_at, edit_comment)
        SELECT dt.row_id, dt.edit_by_user_id, dt.edit_at, dt.edit_comment
        FROM public.%1$I dt
        WHERE dt.batch_seq = $1
          AND dt.operation = 'insert' AND dt.founding_row_id = dt.row_id; -- Only process founding rows for new ESTs
    $$, v_data_table_name /* %1$I */);
    RAISE DEBUG '[Job %] process_enterprise_link_for_establishment (batch_seq=%): Populating temp table for new ESTs with SQL: %', p_job_id, p_batch_seq, v_sql;
    EXECUTE v_sql USING p_batch_seq;

    -- Step 2: Create new enterprises for ESTs in temp_new_est_for_enterprise_creation and map them
    -- temp_created_enterprises.data_row_id will store the founding_row_id of the EST
    IF to_regclass('pg_temp.temp_created_enterprises') IS NOT NULL THEN DROP TABLE temp_created_enterprises; END IF;
    CREATE TEMP TABLE temp_created_enterprises (
        data_row_id INTEGER PRIMARY KEY, -- Stores the founding_row_id of the EST
        enterprise_id INT NOT NULL
    ) ON COMMIT DROP;

    v_created_enterprise_count := 0;
    BEGIN
        WITH new_enterprises AS (
            INSERT INTO public.enterprise (short_name, edit_by_user_id, edit_at, edit_comment)
            SELECT
                NULL, -- short_name: the enterprise is named after its primary unit until someone gives it one (enterprise General info page)
                t.edit_by_user_id,
                t.edit_at,
                t.edit_comment
            FROM temp_new_est_for_enterprise_creation t
            RETURNING id
        ),
        source_with_rn AS (
            SELECT *, ROW_NUMBER() OVER () as rn FROM temp_new_est_for_enterprise_creation
        ),
        created_with_rn AS (
            SELECT id, ROW_NUMBER() OVER () as rn FROM new_enterprises
        )
        INSERT INTO temp_created_enterprises (data_row_id, enterprise_id)
        SELECT s.data_row_id, c.id
        FROM source_with_rn s
        JOIN created_with_rn c ON s.rn = c.rn;

        GET DIAGNOSTICS v_created_enterprise_count = ROW_COUNT;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
        RAISE WARNING '[Job %] process_enterprise_link_for_establishment: Programming error suspected during enterprise creation loop: %', p_job_id, replace(error_message, '%', '%%');
        UPDATE public.import_job SET error = jsonb_build_object('programming_error_process_enterprise_link_est', error_message) WHERE id = p_job_id;
        -- Constraints and temp table cleanup will be handled by the main exception block or successful completion
        RAISE;
    END;

    RAISE DEBUG '[Job %] process_enterprise_link_for_establishment: Created % new enterprises.', p_job_id, v_created_enterprise_count;

    -- Step 3: Update _data table for newly created enterprises (action = 'insert') and their related 'replace' rows
    -- For new informal ESTs linked to new Enterprises, all their initial slices are primary.
    v_sql := format($$
        UPDATE public.%1$I dt SET -- v_data_table_name
            enterprise_id = tce.enterprise_id,
            primary_for_enterprise = TRUE, -- All slices of a new informal EST linked to a new Enterprise are initially primary
            state = %2$L -- 'processing'
        FROM temp_created_enterprises tce -- tce.data_row_id is the founding_row_id
        WHERE dt.batch_seq = $1
          AND dt.founding_row_id = tce.data_row_id -- Link all rows of the entity via founding_row_id
          AND dt.action = 'use'; -- Only update usable rows
    $$, v_data_table_name, 'processing'::public.import_data_state);
    RAISE DEBUG '[Job %] process_enterprise_link_for_establishment (batch_seq=%): Updating _data for new enterprises and their related rows: %', p_job_id, p_batch_seq, v_sql;
    EXECUTE v_sql USING p_batch_seq;
    GET DIAGNOSTICS v_update_count = ROW_COUNT;

    -- Step 4: Update rows that were already processed by analyse step (existing ESTs, action = 'replace') - just advance priority
    v_sql := format($$
        UPDATE public.%1$I dt SET
            state = %2$L
        WHERE dt.batch_seq = $1
          AND dt.operation = 'replace' -- Only update rows for existing ESTs (mode 'establishment_informal' implies no LU link in data)
          AND dt.action = 'use'; -- Only update usable rows
    $$, v_data_table_name /* %1$I */, 'processing' /* %2$L */);
    RAISE DEBUG '[Job %] process_enterprise_link_for_establishment (batch_seq=%): Updating existing ESTs (action=replace, priority only): %', p_job_id, p_batch_seq, v_sql;
    EXECUTE v_sql USING p_batch_seq;

    -- Step 5: Update skipped rows (action = 'skip') - no LCP update needed in processing phase.
    GET DIAGNOSTICS v_update_count = ROW_COUNT; -- Re-using v_update_count, fine for debug
    RAISE DEBUG '[Job %] process_enterprise_link_for_establishment: Advanced priority for % skipped rows.', p_job_id, v_update_count;

    RAISE DEBUG '[Job %] process_enterprise_link_for_establishment (batch_seq=%): Finished operation. Created % enterprises.', p_job_id, p_batch_seq, v_created_enterprise_count;

EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
    RAISE WARNING '[Job %] process_enterprise_link_for_establishment: Unhandled error during operation: %', p_job_id, replace(error_message, '%', '%%');
    -- Update job error
    UPDATE public.import_job
    SET error = jsonb_build_object('process_enterprise_link_for_establishment_error', error_message),
        state = 'finished'
    WHERE id = p_job_id;
    RAISE DEBUG '[Job %] process_enterprise_link_for_establishment: Marked job as failed due to error: %', p_job_id, error_message;
    RAISE; -- Re-raise the original exception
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

CREATE OR REPLACE PROCEDURE import.analyse_activity(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    v_skipped_update_count INT := 0;
    v_sql TEXT;
    v_error_keys_to_clear_arr TEXT[];
    v_job_mode public.import_mode;
    v_source_code_col_name TEXT;
    v_resolved_id_col_name_in_lookup_cte TEXT;
    v_json_key TEXT;
    v_lookup_failed_condition_sql TEXT;
    v_error_json_expr_sql TEXT;
    v_warning_json_expr_sql TEXT;
    v_parent_unit_missing_error_key TEXT;
    v_parent_unit_missing_error_message TEXT;
    v_prelim_update_count INT := 0;
    v_parent_id_check_sql TEXT;
BEGIN
    RAISE DEBUG '[Job %] analyse_activity (Batch) for step_code %: Starting analysis for batch_seq %', p_job_id, p_step_code, p_batch_seq;

    -- Get job details
    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    v_job_mode := (v_job.definition_snapshot->'import_definition'->>'mode')::public.import_mode;

    -- Get the specific step details using p_step_code from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] analyse_activity: Step with code % not found in snapshot. This should not happen if called by import_job_process_phase.', p_job_id, p_step_code;
    END IF;

    RAISE DEBUG '[Job %] analyse_activity: Processing for target % (code: %, priority %)', p_job_id, v_step.name, v_step.code, v_step.priority;

    -- Determine column names and JSON key based on the step being processed
    IF p_step_code = 'primary_activity' THEN
        v_source_code_col_name := 'primary_activity_category_code_raw';
        v_resolved_id_col_name_in_lookup_cte := 'resolved_primary_activity_category_id';
        v_json_key := 'primary_activity_category_code_raw';
    ELSIF p_step_code = 'secondary_activity' THEN
        v_source_code_col_name := 'secondary_activity_category_code_raw';
        v_resolved_id_col_name_in_lookup_cte := 'resolved_secondary_activity_category_id';
        v_json_key := 'secondary_activity_category_code_raw';
    ELSE
        RAISE EXCEPTION '[Job %] analyse_activity: Invalid p_step_code provided: %. Expected ''primary_activity'' or ''secondary_activity''.', p_job_id, p_step_code;
    END IF;
    v_error_keys_to_clear_arr := ARRAY[v_json_key];

    -- SQL condition string for when the lookup for the current activity type fails
    v_lookup_failed_condition_sql := format('dt.%1$I IS NOT NULL AND l.%2$I IS NULL', v_source_code_col_name, v_resolved_id_col_name_in_lookup_cte);

    -- SQL expression string for constructing the error JSON object for the current activity type
    v_error_json_expr_sql := format('jsonb_build_object(%1$L, ''Not found'')', v_json_key);

    -- SQL expression string for constructing the warnings JSON object for the current activity type
    v_warning_json_expr_sql := format('jsonb_build_object(%1$L, dt.%2$I)', v_json_key, v_source_code_col_name);

    -- PERF: Removed IS NOT NULL from join conditions to enable hash join optimization.
    -- NULL codes won't match any category code anyway (NULL = 'x' evaluates to NULL/false).
    -- This reduces query time from O(n^2) nested loop to O(n) hash join.
    v_sql := format($$
        WITH lookups AS (
            SELECT
                dt_sub.row_id AS data_row_id,
                pac.id as resolved_primary_activity_category_id,
                sac.id as resolved_secondary_activity_category_id
            FROM public.%1$I dt_sub -- Target data table
            LEFT JOIN public.activity_category_enabled pac ON pac.code = dt_sub.primary_activity_category_code_raw
            LEFT JOIN public.activity_category_enabled sac ON sac.code = dt_sub.secondary_activity_category_code_raw
            WHERE dt_sub.batch_seq = $1
        )
        UPDATE public.%1$I dt SET -- Target data table
            primary_activity_category_id = CASE
                                               WHEN %2$L = 'primary_activity' THEN l.resolved_primary_activity_category_id
                                               ELSE dt.primary_activity_category_id
                                           END,
            secondary_activity_category_id = CASE
                                                 WHEN %2$L = 'secondary_activity' THEN l.resolved_secondary_activity_category_id
                                                 ELSE dt.secondary_activity_category_id
                                             END,
            -- An unknown code under Empty clears refuses the row (owner 2026-12-01 22:02): the merge
            -- would clear the stored activity. Under Empty keeps it is a warning.
            state = CASE WHEN %7$L::boolean AND (%4$s) THEN 'error'::public.import_data_state
                         ELSE 'analysing'::public.import_data_state END,
            action = CASE WHEN %7$L::boolean AND (%4$s) THEN 'skip'::public.import_row_action_type ELSE dt.action END,
            errors = CASE WHEN %7$L::boolean AND (%4$s)
                          THEN (dt.errors - %3$L::TEXT[]) || jsonb_build_object(%8$L, %9$s)
                          ELSE dt.errors - %3$L::TEXT[] END,
            warnings = CASE
                                WHEN NOT %7$L::boolean AND (%4$s) THEN
                                    dt.warnings || jsonb_strip_nulls(%5$s)
                                ELSE
                                    dt.warnings - %3$L::TEXT[]
                            END,
            last_completed_priority = %6$L::INTEGER
        FROM lookups l
        WHERE dt.row_id = l.data_row_id AND dt.action IS DISTINCT FROM 'skip';
    $$,
        v_data_table_name,
        p_step_code,
        v_error_keys_to_clear_arr,
        v_lookup_failed_condition_sql,
        v_warning_json_expr_sql,
        v_step.priority,
        -- The columns this job clears (Empty clears): an unknown code in this one refuses the row.
        v_source_code_col_name = ANY (import.empty_cell_clear_columns(v_job)),  -- %7$L
        v_json_key,  -- %8$L
        -- The error naming the unknown code (the activity category column of this step).
        format($msg$'The activity category ''' || dt.%1$I || ''' is not a activity category in use. Fix the code, or leave the cell empty to clear the stored activity category (this job clears what a cell leaves empty, "Empty clears").'$msg$, v_source_code_col_name)  -- %9$s
    );

    RAISE DEBUG '[Job %] analyse_activity: Single-pass batch update for non-skipped rows for step % (activity issues now non-fatal for all modes): %', p_job_id, p_step_code, v_sql;

    BEGIN
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_activity: Updated % non-skipped rows in single pass for step %.', p_job_id, v_update_count, p_step_code;

        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name, v_error_keys_to_clear_arr);
        RAISE DEBUG '[Job %] analyse_activity: Counting errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql
        INTO v_error_count
        USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_activity: Estimated errors in this step for batch: %', p_job_id, v_error_count;

    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_activity: Error during single-pass batch update for step %: %', p_job_id, p_step_code, SQLERRM;
        UPDATE public.import_job
        SET error = jsonb_build_object('analyse_activity_batch_error', SQLERRM, 'step_code', p_step_code)::TEXT,
            state = 'failed'
        WHERE id = p_job_id;
        RAISE DEBUG '[Job %] analyse_activity: Marked job as failed due to error in step %: %', p_job_id, p_step_code, SQLERRM;
    END;

    -- Unconditionally advance priority for all rows in batch to ensure progress
    v_sql := format($$
        UPDATE public.%1$I dt SET
            last_completed_priority = %2$L
        WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L;
    $$, v_data_table_name, v_step.priority);
    RAISE DEBUG '[Job %] analyse_activity: Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;
    GET DIAGNOSTICS v_skipped_update_count = ROW_COUNT;
    RAISE DEBUG '[Job %] analyse_activity: Advanced last_completed_priority for % total rows in batch for step %.', p_job_id, v_skipped_update_count, p_step_code;

    RAISE DEBUG '[Job %] analyse_activity (Batch): Finished analysis for batch for step %. Errors newly marked in this step: %', p_job_id, p_step_code, v_error_count;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_data_source(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_sql TEXT;
    v_update_count INT;
    v_skipped_update_count INT;
BEGIN
    RAISE DEBUG '[Job %] analyse_data_source (Batch): Starting analysis for batch_seq %.', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] Step % not found in snapshot', p_job_id, p_step_code; END IF;

    v_sql := format($SQL$
        WITH
        batch_data AS (
            SELECT dt.row_id, dt.data_source_code_raw AS data_source_code
            FROM public.%1$I dt
            WHERE dt.batch_seq = $1 AND dt.action IS DISTINCT FROM 'skip'
        ),
        distinct_codes AS (
            SELECT data_source_code AS code
            FROM batch_data
            WHERE NULLIF(data_source_code, '') IS NOT NULL
            GROUP BY 1
        ),
        resolved_codes AS (
            SELECT
                dc.code,
                ds.id as resolved_id
            FROM distinct_codes dc
            LEFT JOIN public.data_source_enabled ds ON ds.code = dc.code
        ),
        lookups AS (
            SELECT
                bd.row_id,
                rc.resolved_id as resolved_data_source_id
            FROM batch_data bd
            LEFT JOIN resolved_codes rc ON bd.data_source_code = rc.code
        )
        UPDATE public.%1$I dt SET
            data_source_id = COALESCE(l.resolved_data_source_id, dt.data_source_id), -- Only update if resolved, don't nullify
            -- An unknown code under Empty clears refuses the row (owner 2026-12-01 22:02): the merge
            -- would clear the stored data source. Under Empty keeps it is a warning.
            state = CASE WHEN %3$L::boolean AND NULLIF(dt.data_source_code_raw, '') IS NOT NULL AND l.resolved_data_source_id IS NULL
                         THEN 'error'::public.import_data_state ELSE dt.state END,
            action = CASE WHEN %3$L::boolean AND NULLIF(dt.data_source_code_raw, '') IS NOT NULL AND l.resolved_data_source_id IS NULL
                          THEN 'skip'::public.import_row_action_type ELSE dt.action END,
            errors = (dt.errors - 'data_source_code_raw') || jsonb_strip_nulls(jsonb_build_object('data_source_code_raw',
                CASE WHEN %3$L::boolean AND NULLIF(dt.data_source_code_raw, '') IS NOT NULL AND l.resolved_data_source_id IS NULL
                     THEN 'The data source ''' || dt.data_source_code_raw || ''' is not a data source in use. Fix the code, or leave the cell empty to clear the stored data source (this job clears what a cell leaves empty, "Empty clears").' END)),
            warnings = jsonb_strip_nulls(
                (COALESCE(dt.warnings, '{}'::jsonb) - 'data_source_code_raw') ||
                jsonb_build_object('data_source_code_raw',
                    CASE
                        WHEN NOT %3$L::boolean AND NULLIF(dt.data_source_code_raw, '') IS NOT NULL AND l.resolved_data_source_id IS NULL THEN dt.data_source_code_raw
                        ELSE NULL
                    END
                )
            ),
            last_completed_priority = %2$L
        FROM lookups l
        WHERE dt.row_id = l.row_id;
    $SQL$, v_job.data_table_name, v_step.priority,
        'data_source_code_raw' = ANY (import.empty_cell_clear_columns(v_job)) /* %3$L: the job clears the data source */);

    RAISE DEBUG '[Job %] analyse_data_source (Batch): Updating non-skipped rows with SQL: %', p_job_id, v_sql;
    BEGIN
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_data_source (Batch): Updated % non-skipped rows.', p_job_id, v_update_count;
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_data_source: Error during batch update: %', p_job_id, SQLERRM;
        UPDATE public.import_job SET error = jsonb_build_object('analyse_data_source_batch_error', SQLERRM)::TEXT, state = 'failed' WHERE id = p_job_id;
        -- Don't re-raise - job is marked as failed
    END;

    -- Unconditionally advance priority for all rows in batch to ensure progress
    v_sql := format('UPDATE public.%I dt SET last_completed_priority = %s WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %s', v_job.data_table_name, v_step.priority, v_step.priority);
    RAISE DEBUG '[Job %] analyse_data_source (Batch): Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;
    GET DIAGNOSTICS v_skipped_update_count = ROW_COUNT;
    RAISE DEBUG '[Job %] analyse_data_source (Batch): Advanced last_completed_priority for % total rows in batch.', p_job_id, v_skipped_update_count;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_establishment(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    v_sql TEXT;
    v_error_keys_to_clear_arr TEXT[] := ARRAY['name_raw', 'sector_code_raw', 'unit_size_code_raw', 'birth_date_raw', 'death_date_raw', 'status_code_raw', 'establishment'];
    v_warning_keys_arr TEXT[] := ARRAY['sector_code_raw', 'unit_size_code_raw', 'birth_date_raw', 'death_date_raw', 'valid_from_raw'];
BEGIN
    RAISE DEBUG '[Job %] analyse_establishment (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'establishment';
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] establishment target not found in snapshot', p_job_id; END IF;

    -- Step 1: Materialize the batch data into a temp table for performance.
    -- 2tsdqp: parent_id is the row's link to its parent, which a new version of the establishment
    -- needs: its legal unit (establishment_formal) or its enterprise (establishment_informal).
    IF to_regclass('pg_temp.t_batch_data') IS NOT NULL THEN DROP TABLE t_batch_data; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_batch_data ON COMMIT DROP AS
        SELECT dt.row_id, dt.operation, dt.name_raw, dt.status_id, establishment_id,
               dt.sector_code_raw, dt.unit_size_code_raw, dt.birth_date_raw, dt.death_date_raw,
               dt.valid_from, dt.valid_until, dt.founding_row_id, dt.%2$I AS parent_id
        FROM %1$I dt
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip';
    $$, v_data_table_name,
        CASE WHEN v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_informal'
             THEN 'enterprise_id' ELSE 'legal_unit_id' END);
    EXECUTE v_sql USING p_batch_seq;

    ANALYZE t_batch_data;

    -- Step 2: Resolve all distinct codes and dates from the batch in separate temp tables.
    IF to_regclass('pg_temp.t_resolved_codes') IS NOT NULL THEN DROP TABLE t_resolved_codes; END IF;
    CREATE TEMP TABLE t_resolved_codes ON COMMIT DROP AS
    WITH distinct_codes AS (
        SELECT sector_code_raw AS code, 'sector' AS type FROM t_batch_data WHERE NULLIF(sector_code_raw, '') IS NOT NULL
        UNION SELECT unit_size_code_raw AS code, 'unit_size' AS type FROM t_batch_data WHERE NULLIF(unit_size_code_raw, '') IS NOT NULL
    )
    SELECT
        dc.code, dc.type, COALESCE(s.id, us.id) AS resolved_id
    FROM distinct_codes dc
    LEFT JOIN public.sector_enabled s ON dc.type = 'sector' AND dc.code = s.code
    LEFT JOIN public.unit_size_enabled us ON dc.type = 'unit_size' AND dc.code = us.code;

    IF to_regclass('pg_temp.t_resolved_dates') IS NOT NULL THEN DROP TABLE t_resolved_dates; END IF;
    CREATE TEMP TABLE t_resolved_dates ON COMMIT DROP AS
    WITH distinct_dates AS (
        SELECT birth_date_raw AS date_string FROM t_batch_data WHERE NULLIF(birth_date_raw, '') IS NOT NULL
        UNION SELECT death_date_raw AS date_string FROM t_batch_data WHERE NULLIF(death_date_raw, '') IS NOT NULL
    )
    SELECT dd.date_string, sc.p_value, sc.p_error_message
    FROM distinct_dates dd
    LEFT JOIN LATERAL import.safe_cast_to_date(dd.date_string) AS sc ON TRUE;

    ANALYZE t_resolved_codes;
    ANALYZE t_resolved_dates;

    -- Rows that start their unit's timeline (STATBUS-580): no other row of the same unit in this file
    -- (founding_row_id, all batches) and no stored version of the unit starts earlier. Only such a row can
    -- move its valid_from back to the birth date; later pieces start after an earlier piece by design.
    IF to_regclass('pg_temp.t_timeline_start') IS NOT NULL THEN DROP TABLE t_timeline_start; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_timeline_start ON COMMIT DROP AS
        SELECT bd.row_id
        FROM t_batch_data AS bd
        WHERE NOT EXISTS (SELECT 1 FROM public.%1$I AS other
                           WHERE other.founding_row_id = bd.founding_row_id
                             AND other.valid_from < bd.valid_from
                             AND other.action IS DISTINCT FROM 'skip')
          AND NOT EXISTS (SELECT 1 FROM public.establishment AS stored
                           WHERE stored.id = bd.establishment_id
                             AND stored.valid_from < bd.valid_from);
    $$, v_data_table_name /* %1$I */);
    EXECUTE v_sql;

    -- 2tsdqp: when each existing establishment in the batch first exists. A row that starts before it
    -- asks the merge (insert_or_update = MERGE_ENTITY_PATCH) to create that earlier stretch from the
    -- file's columns alone, so the row must carry what a new version needs: a name and its parent.
    -- 2tsdqp: t_unit_first was this table's name in migration 20261128165630.
    IF to_regclass('pg_temp.t_unit_first') IS NOT NULL THEN DROP TABLE t_unit_first; END IF;
    IF to_regclass('pg_temp.t_unit_life') IS NOT NULL THEN DROP TABLE t_unit_life; END IF;
    -- 2tsdqp: the stretches each existing establishment in the batch has a stored version for. Where a
    -- row reaches outside them (before the first, in a gap, after the last), the merge creates it there
    -- from the file's columns alone, so the row must carry a name and its parent.
    CREATE TEMP TABLE t_unit_life ON COMMIT DROP AS
    SELECT stored.id AS establishment_id,
           min(stored.valid_from) AS first_valid_from,
           range_agg(daterange(stored.valid_from, stored.valid_until)) AS life
    FROM public.establishment AS stored
    WHERE stored.id IN (SELECT bd.establishment_id FROM t_batch_data AS bd WHERE bd.establishment_id IS NOT NULL)
    GROUP BY stored.id;

    -- Step 3: Perform the main update using the pre-resolved lookup tables.
    v_sql := format($SQL$
        WITH lookups_base AS (
            SELECT
                bd.row_id as data_row_id, bd.valid_from, bd.valid_until,
                bd.operation, bd.name_raw as name, bd.status_id, bd.establishment_id, bd.parent_id,
                bd.sector_code_raw as sector_code, bd.unit_size_code_raw as unit_size_code,
                bd.birth_date_raw as birth_date, bd.death_date_raw as death_date,
                s.resolved_id as resolved_sector_id,
                us.resolved_id as resolved_unit_size_id,
                b_date.p_value as resolved_typed_birth_date,
                b_date.p_error_message as birth_date_error_msg,
                d_date.p_value as resolved_typed_death_date,
                d_date.p_error_message as death_date_error_msg
            FROM t_batch_data bd
            LEFT JOIN t_resolved_codes s ON bd.sector_code_raw = s.code AND s.type = 'sector'
            LEFT JOIN t_resolved_codes us ON bd.unit_size_code_raw = us.code AND us.type = 'unit_size'
            LEFT JOIN t_resolved_dates b_date ON bd.birth_date_raw = b_date.date_string
            LEFT JOIN t_resolved_dates d_date ON bd.death_date_raw = d_date.date_string
        ), lookups AS (
            SELECT lb.*,
                   -- STATBUS-580: born earlier in the same year as the period this row starts the unit's timeline
                   -- with, so history counts the unit as added in that month, not as born.
                   (ts.row_id IS NOT NULL
                    AND lb.resolved_typed_birth_date < lb.valid_from
                    AND date_trunc('year', lb.resolved_typed_birth_date) = date_trunc('year', lb.valid_from)) AS born_before_timeline,
                   -- 2tsdqp: the first date of an existing establishment this row would create earlier
                   -- without what a new version needs.
                   CASE WHEN uf.first_valid_from > lb.valid_from
                             AND (NULLIF(trim(lb.name), '') IS NULL OR lb.parent_id IS NULL)
                        THEN uf.first_valid_from END AS incomplete_before,
                   -- 2tsdqp: the first stretch from the establishment's first date on that this row reaches
                   -- without what a new version needs, and the establishment has no version for.
                   CASE WHEN uf.first_valid_from <= lb.valid_from
                             AND (NULLIF(trim(lb.name), '') IS NULL OR lb.parent_id IS NULL)
                        THEN (SELECT r FROM unnest(datemultirange(daterange(lb.valid_from, lb.valid_until)) - uf.life) AS r
                              ORDER BY lower(r) LIMIT 1) END AS incomplete_in
            FROM lookups_base AS lb
            LEFT JOIN t_timeline_start AS ts ON ts.row_id = lb.data_row_id
            LEFT JOIN t_unit_life AS uf ON uf.establishment_id = lb.establishment_id
        )
        UPDATE public.%1$I dt SET
            name = NULLIF(trim(l.name), ''),
            sector_id = CASE WHEN %5$L::boolean THEN NULL ELSE l.resolved_sector_id END,
            unit_size_id = l.resolved_unit_size_id,
            birth_date = l.resolved_typed_birth_date,
            death_date = l.resolved_typed_death_date,
            state = CASE
                        WHEN l.establishment_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'error'::public.import_data_state
                        WHEN %6$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN 'error'::public.import_data_state
                        WHEN l.incomplete_before IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.incomplete_in IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.establishment_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN 'error'::public.import_data_state
                        WHEN ('sector_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN 'error'::public.import_data_state
                        ELSE 'analysing'::public.import_data_state
                    END,
            action = CASE
                        WHEN l.establishment_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN %6$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.incomplete_before IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.incomplete_in IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.establishment_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN ('sector_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN 'skip'::public.import_row_action_type
                        ELSE dt.action
                     END,
            errors = CASE
                        WHEN l.establishment_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw', 'Missing required name')
                        WHEN %6$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw',
                                'The name is empty. In this job an empty cell clears the stored value ("Empty clears"), and an establishment'
                                || ' cannot be without a name. Give the name, or import with "Empty keeps".')
                        WHEN l.incomplete_before IS NOT NULL THEN
                            dt.errors || jsonb_build_object('establishment',
                                'This establishment exists from ' || l.incomplete_before || '. A row starting ' || l.valid_from
                                || ' would create it earlier and needs '
                                || concat_ws(' and ',
                                       CASE WHEN NULLIF(trim(l.name), '') IS NULL THEN 'a name' END,
                                       CASE WHEN l.parent_id IS NULL THEN %4$L END)
                                || '. Start the row on ' || l.incomplete_before || ' or later, or give them.')
                        WHEN l.incomplete_in IS NOT NULL THEN
                            dt.errors || jsonb_build_object('establishment',
                                'This establishment has no version from ' || lower(l.incomplete_in)
                                || CASE WHEN upper_inf(l.incomplete_in) OR upper(l.incomplete_in) = 'infinity'::date THEN ' on'
                                        ELSE ' to ' || (upper(l.incomplete_in) - 1) END
                                || '. A row reaching it would create the establishment there and needs '
                                || concat_ws(' and ',
                                       CASE WHEN NULLIF(trim(l.name), '') IS NULL THEN 'a name' END,
                                       CASE WHEN l.parent_id IS NULL THEN %4$L END)
                                || '. Give them, or keep the row within its existing versions.')
                        -- 2tsdqp: an establishment of a legal unit takes its sector from its legal unit
                        -- (constraint 'enterprise_id enables sector_id'); one directly under an
                        -- enterprise keeps its own.
                        WHEN %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL THEN
                            dt.errors || jsonb_build_object('sector_code_raw',
                                'An establishment of a legal unit has the sector of its legal unit, so it cannot have its own ('
                                || l.sector_code || '). Leave the sector out, or set it on the legal unit.')
                        WHEN l.establishment_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN
                            dt.errors || jsonb_build_object('status_code_raw',
                                'A new unit needs a status, and no status is marked as the default. Give the status in the file, or mark a status as the default.')
                        WHEN ('sector_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN
                            (dt.errors - %2$L::TEXT[]) || jsonb_strip_nulls(jsonb_build_object('sector_code_raw', CASE WHEN 'sector_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN 'The sector ''' || l.sector_code || ''' is not a sector in use. Fix the code, or leave the cell empty to clear the stored sector (this job clears what a cell leaves empty, "Empty clears").' END) || jsonb_build_object('unit_size_code_raw', CASE WHEN 'unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN 'The unit size ''' || l.unit_size_code || ''' is not a unit size in use. Fix the code, or leave the cell empty to clear the stored unit size (this job clears what a cell leaves empty, "Empty clears").' END))
                        ELSE
                            dt.errors - %2$L::TEXT[]
                    END,
            warnings = CASE
                                WHEN l.operation = 'update' OR NULLIF(trim(l.name), '') IS NOT NULL THEN
                                    jsonb_strip_nulls(
                                     (dt.warnings - %3$L::TEXT[]) ||
                                     jsonb_build_object('sector_code_raw', CASE WHEN NOT 'sector_code_raw' = ANY (%7$L::text[]) AND NOT %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN l.sector_code ELSE NULL END) ||
                                     jsonb_build_object('unit_size_code_raw', CASE WHEN NOT 'unit_size_code_raw' = ANY (%7$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN l.unit_size_code ELSE NULL END) ||
                                     jsonb_build_object('birth_date_raw', CASE
                                         WHEN NULLIF(l.birth_date, '') IS NOT NULL AND l.birth_date_error_msg IS NOT NULL THEN l.birth_date
                                         ELSE NULL END) ||
                                     -- STATBUS-580: the birth date is the fact; valid_from is the field to correct.
                                     jsonb_build_object('valid_from_raw', CASE
                                         WHEN l.born_before_timeline THEN
                                             'After the birth date ' || l.resolved_typed_birth_date || ' in the same year. If the unit existed from birth, set valid_from to '
                                             || l.resolved_typed_birth_date || '. Why: history counts the unit as added in ' || to_char(l.valid_from, 'FMMonth YYYY')
                                             || ', not as born, so it is missing from the births of ' || to_char(l.valid_from, 'YYYY') || '.'
                                         ELSE NULL END) ||
                                     jsonb_build_object('death_date_raw', CASE WHEN NULLIF(l.death_date, '') IS NOT NULL AND l.death_date_error_msg IS NOT NULL THEN l.death_date ELSE NULL END)
                                    )
                                ELSE dt.warnings
                            END
        FROM lookups l
        WHERE dt.row_id = l.data_row_id;
    $SQL$,
        v_data_table_name,            -- %1$I
        v_error_keys_to_clear_arr,    -- %2$L
        v_warning_keys_arr,           -- %3$L
        CASE WHEN v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_informal'
             THEN 'its enterprise' ELSE 'its legal unit' END,  -- %4$L
        v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_formal',  -- %5$L: the sector is its legal unit's
        -- dbmsxy: under Empty clears an empty name cell would empty the stored name, which a unit needs.
        v_job.empty_cells = 'upsert' AND EXISTS (
            SELECT 1 FROM public.import_job_column AS jc
             WHERE jc.job_id = v_job.id AND jc.use = 'used' AND jc.data_column = 'name_raw'),  -- %6$L
        -- The columns this job clears (Empty clears): an unknown code in one of them refuses the row.
        import.empty_cell_clear_columns(v_job)  -- %7$L
    );

    BEGIN
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_establishment: Updated % rows in batch.', p_job_id, v_update_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_establishment: Error during batch update: %', p_job_id, SQLERRM;
        UPDATE public.import_job SET error = jsonb_build_object('analyse_establishment_batch_error', SQLERRM)::TEXT, state = 'failed' WHERE id = p_job_id;
        -- Don't re-raise - job is marked as failed
    END;

    -- Unconditionally advance priority for all rows in batch to ensure progress
    v_sql := format('UPDATE public.%1$I dt SET last_completed_priority = %2$L WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L',
                    v_data_table_name, v_step.priority);
    RAISE DEBUG '[Job %] analyse_establishment: Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;

    BEGIN
        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name, v_error_keys_to_clear_arr);
        RAISE DEBUG '[Job %] analyse_establishment: Counting errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_establishment: Estimated errors in this step for batch: %', p_job_id, v_error_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_establishment: Error during error count: %', p_job_id, SQLERRM;
    END;

    -- Propagate errors to all rows of a new entity if one fails (best-effort)
    BEGIN
        CALL import.propagate_fatal_error_to_entity_batch(p_job_id, v_data_table_name, p_batch_seq, v_error_keys_to_clear_arr, 'analyse_establishment');
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_establishment: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    -- Resolve primary conflicts (best-effort)
    BEGIN
        IF v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_formal' THEN
            v_sql := format($$
                WITH BatchPrimaries AS (
                    SELECT src.row_id, FIRST_VALUE(src.row_id) OVER (PARTITION BY src.legal_unit_id, daterange(src.valid_from, src.valid_until, '[)') ORDER BY src.establishment_id ASC NULLS LAST, src.row_id ASC) as winner_row_id
                    FROM public.%1$I src WHERE src.batch_seq = $1 AND src.primary_for_legal_unit = true AND src.legal_unit_id IS NOT NULL
                )
                UPDATE public.%1$I dt SET primary_for_legal_unit = false FROM BatchPrimaries bp
                WHERE dt.row_id = bp.row_id AND dt.row_id != bp.winner_row_id AND dt.primary_for_legal_unit = true;
            $$, v_data_table_name);
            RAISE DEBUG '[Job %] analyse_establishment: Resolving primary conflicts (formal) with SQL: %', p_job_id, v_sql;
            EXECUTE v_sql USING p_batch_seq;
        ELSIF v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_informal' THEN
            v_sql := format($$
                WITH BatchPrimaries AS (
                    SELECT src.row_id, FIRST_VALUE(src.row_id) OVER (PARTITION BY src.enterprise_id, daterange(src.valid_from, src.valid_until, '[)') ORDER BY src.establishment_id ASC NULLS LAST, src.row_id ASC) as winner_row_id
                    FROM public.%1$I src WHERE src.batch_seq = $1 AND src.primary_for_enterprise = true AND src.enterprise_id IS NOT NULL
                )
                UPDATE public.%1$I dt SET primary_for_enterprise = false FROM BatchPrimaries bp
                WHERE dt.row_id = bp.row_id AND dt.row_id != bp.winner_row_id AND dt.primary_for_enterprise = true;
            $$, v_data_table_name);
            RAISE DEBUG '[Job %] analyse_establishment: Resolving primary conflicts (informal) with SQL: %', p_job_id, v_sql;
            EXECUTE v_sql USING p_batch_seq;
        END IF;
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_establishment: Non-fatal error during primary conflict resolution: %', p_job_id, SQLERRM;
    END;

    RAISE DEBUG '[Job %] analyse_establishment (Batch): Finished analysis for batch. Total errors in batch: %', p_job_id, v_error_count;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_legal_unit(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_sql TEXT;
    v_update_count INT := 0;
    v_error_count INT := 0;
    v_data_table_name TEXT;
    v_error_keys_to_clear_arr TEXT[] := ARRAY['name_raw', 'legal_form_code_raw', 'sector_code_raw', 'unit_size_code_raw', 'birth_date_raw', 'death_date_raw', 'status_code_raw', 'legal_unit'];
    v_warning_keys_arr TEXT[] := ARRAY['legal_form_code_raw', 'sector_code_raw', 'unit_size_code_raw', 'birth_date_raw', 'death_date_raw', 'valid_from_raw']; -- Keys that go into warnings
BEGIN
    RAISE DEBUG '[Job %] analyse_legal_unit (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'legal_unit';
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] legal_unit target step not found in snapshot', p_job_id; END IF;

    -- Step 1: Materialize the batch data into a temp table for performance.
    IF to_regclass('pg_temp.t_batch_data') IS NOT NULL THEN DROP TABLE t_batch_data; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_batch_data ON COMMIT DROP AS
        SELECT dt.row_id, dt.operation, dt.name_raw, dt.status_id, dt.legal_unit_id,
               dt.legal_form_code_raw, dt.sector_code_raw, dt.unit_size_code_raw,
               dt.birth_date_raw, dt.death_date_raw, dt.valid_from, dt.valid_until, dt.founding_row_id
        FROM %I dt
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip';
    $$, v_data_table_name);
    EXECUTE v_sql USING p_batch_seq;

    ANALYZE t_batch_data;

    -- Step 2: Resolve all distinct codes and dates from the batch in separate temp tables.
    IF to_regclass('pg_temp.t_resolved_codes') IS NOT NULL THEN DROP TABLE t_resolved_codes; END IF;
    CREATE TEMP TABLE t_resolved_codes ON COMMIT DROP AS
    WITH distinct_codes AS (
        SELECT legal_form_code_raw AS code, 'legal_form' AS type FROM t_batch_data WHERE NULLIF(legal_form_code_raw, '') IS NOT NULL
        UNION SELECT sector_code_raw AS code, 'sector' AS type FROM t_batch_data WHERE NULLIF(sector_code_raw, '') IS NOT NULL
        UNION SELECT unit_size_code_raw AS code, 'unit_size' AS type FROM t_batch_data WHERE NULLIF(unit_size_code_raw, '') IS NOT NULL
    )
    SELECT
        dc.code, dc.type, COALESCE(lf.id, s.id, us.id) AS resolved_id
    FROM distinct_codes dc
    LEFT JOIN public.legal_form_enabled lf ON dc.type = 'legal_form' AND dc.code = lf.code
    LEFT JOIN public.sector_enabled s ON dc.type = 'sector' AND dc.code = s.code
    LEFT JOIN public.unit_size_enabled us ON dc.type = 'unit_size' AND dc.code = us.code;

    IF to_regclass('pg_temp.t_resolved_dates') IS NOT NULL THEN DROP TABLE t_resolved_dates; END IF;
    CREATE TEMP TABLE t_resolved_dates ON COMMIT DROP AS
    WITH distinct_dates AS (
        SELECT birth_date_raw AS date_string FROM t_batch_data WHERE NULLIF(birth_date_raw, '') IS NOT NULL
        UNION SELECT death_date_raw AS date_string FROM t_batch_data WHERE NULLIF(death_date_raw, '') IS NOT NULL
    )
    SELECT dd.date_string, sc.p_value, sc.p_error_message
    FROM distinct_dates dd
    LEFT JOIN LATERAL import.safe_cast_to_date(dd.date_string) AS sc ON TRUE;

    ANALYZE t_resolved_codes;
    ANALYZE t_resolved_dates;

    -- Rows that start their unit's timeline (STATBUS-580): no other row of the same unit in this file
    -- (founding_row_id, all batches) and no stored version of the unit starts earlier. Only such a row can
    -- move its valid_from back to the birth date; later pieces start after an earlier piece by design.
    IF to_regclass('pg_temp.t_timeline_start') IS NOT NULL THEN DROP TABLE t_timeline_start; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_timeline_start ON COMMIT DROP AS
        SELECT bd.row_id
        FROM t_batch_data AS bd
        WHERE NOT EXISTS (SELECT 1 FROM public.%1$I AS other
                           WHERE other.founding_row_id = bd.founding_row_id
                             AND other.valid_from < bd.valid_from
                             AND other.action IS DISTINCT FROM 'skip')
          AND NOT EXISTS (SELECT 1 FROM public.legal_unit AS stored
                           WHERE stored.id = bd.legal_unit_id
                             AND stored.valid_from < bd.valid_from);
    $$, v_data_table_name /* %1$I */);
    EXECUTE v_sql;

    -- 2tsdqp: when each existing legal unit in the batch first exists. A row that starts before it
    -- asks the merge (insert_or_update = MERGE_ENTITY_PATCH) to create that earlier stretch from the
    -- file's columns alone, so the row must carry what a new version needs: a name.
    -- 2tsdqp: t_unit_first was this table's name in migration 20261128165630.
    IF to_regclass('pg_temp.t_unit_first') IS NOT NULL THEN DROP TABLE t_unit_first; END IF;
    IF to_regclass('pg_temp.t_unit_life') IS NOT NULL THEN DROP TABLE t_unit_life; END IF;
    -- 2tsdqp: the stretches each existing legal unit in the batch has a stored version for. Where a row
    -- reaches outside them (before the first, in a gap, after the last), the merge creates the unit there
    -- from the file's columns alone, so the row must carry a name.
    CREATE TEMP TABLE t_unit_life ON COMMIT DROP AS
    SELECT stored.id AS legal_unit_id,
           min(stored.valid_from) AS first_valid_from,
           range_agg(daterange(stored.valid_from, stored.valid_until)) AS life
    FROM public.legal_unit AS stored
    WHERE stored.id IN (SELECT bd.legal_unit_id FROM t_batch_data AS bd WHERE bd.legal_unit_id IS NOT NULL)
    GROUP BY stored.id;

    -- Step 3: Perform the main update using the pre-resolved lookup tables.
    v_sql := format($SQL$
        WITH lookups_base AS (
            SELECT
                bd.row_id as data_row_id, bd.valid_from, bd.valid_until,
                bd.operation, bd.name_raw as name, bd.status_id, bd.legal_unit_id,
                bd.legal_form_code_raw as legal_form_code,
                bd.sector_code_raw as sector_code,
                bd.unit_size_code_raw as unit_size_code,
                bd.birth_date_raw as birth_date,
                bd.death_date_raw as death_date,
                lf.resolved_id as resolved_legal_form_id,
                s.resolved_id as resolved_sector_id,
                us.resolved_id as resolved_unit_size_id,
                b_date.p_value as resolved_typed_birth_date,
                b_date.p_error_message as birth_date_error_msg,
                d_date.p_value as resolved_typed_death_date,
                d_date.p_error_message as death_date_error_msg
            FROM t_batch_data bd
            LEFT JOIN t_resolved_codes lf ON bd.legal_form_code_raw = lf.code AND lf.type = 'legal_form'
            LEFT JOIN t_resolved_codes s ON bd.sector_code_raw = s.code AND s.type = 'sector'
            LEFT JOIN t_resolved_codes us ON bd.unit_size_code_raw = us.code AND us.type = 'unit_size'
            LEFT JOIN t_resolved_dates b_date ON bd.birth_date_raw = b_date.date_string
            LEFT JOIN t_resolved_dates d_date ON bd.death_date_raw = d_date.date_string
        ), lookups AS (
            SELECT lb.*,
                   -- STATBUS-580: born earlier in the same year as the period this row starts the unit's timeline
                   -- with, so history counts the unit as added in that month, not as born.
                   (ts.row_id IS NOT NULL
                    AND lb.resolved_typed_birth_date < lb.valid_from
                    AND date_trunc('year', lb.resolved_typed_birth_date) = date_trunc('year', lb.valid_from)) AS born_before_timeline,
                   -- 2tsdqp: the first date of an existing unit this nameless row would create earlier.
                   CASE WHEN uf.first_valid_from > lb.valid_from AND NULLIF(trim(lb.name), '') IS NULL
                        THEN uf.first_valid_from END AS needs_name_before,
                   -- 2tsdqp: the first stretch from the unit's first date on that this nameless row reaches
                   -- and the unit has no version for (a gap, or after its last version).
                   CASE WHEN uf.first_valid_from <= lb.valid_from AND NULLIF(trim(lb.name), '') IS NULL
                        THEN (SELECT r FROM unnest(datemultirange(daterange(lb.valid_from, lb.valid_until)) - uf.life) AS r
                              ORDER BY lower(r) LIMIT 1) END AS needs_name_in
            FROM lookups_base AS lb
            LEFT JOIN t_timeline_start AS ts ON ts.row_id = lb.data_row_id
            LEFT JOIN t_unit_life AS uf ON uf.legal_unit_id = lb.legal_unit_id
        )
        UPDATE public.%1$I dt SET
            name = NULLIF(trim(l.name), ''),
            legal_form_id = l.resolved_legal_form_id,
            sector_id = l.resolved_sector_id,
            unit_size_id = l.resolved_unit_size_id,
            birth_date = l.resolved_typed_birth_date,
            death_date = l.resolved_typed_death_date,
            state = CASE
                        WHEN l.legal_unit_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'error'::public.import_data_state
                        WHEN %4$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN 'error'::public.import_data_state
                        WHEN l.needs_name_before IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.needs_name_in IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.legal_unit_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN 'error'::public.import_data_state
                        WHEN ('legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL) OR ('sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN 'error'::public.import_data_state
                        ELSE 'analysing'::public.import_data_state
                    END,
            action = CASE
                        WHEN l.legal_unit_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN %4$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.needs_name_before IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.needs_name_in IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.legal_unit_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN ('legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL) OR ('sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN 'skip'::public.import_row_action_type
                        ELSE dt.action
                     END,
            errors = CASE
                        WHEN l.legal_unit_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw', 'Missing required name for legal unit.')
                        WHEN %4$L::boolean AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw',
                                'The name is empty. In this job an empty cell clears the stored value ("Empty clears"), and a legal unit'
                                || ' cannot be without a name. Give the name, or import with "Empty keeps".')
                        WHEN l.needs_name_before IS NOT NULL THEN
                            dt.errors || jsonb_build_object('name_raw',
                                'This legal unit exists from ' || l.needs_name_before || '. A row starting ' || l.valid_from
                                || ' would create it earlier and needs a name. Start the row on ' || l.needs_name_before
                                || ' or later, or give the name.')
                        WHEN l.needs_name_in IS NOT NULL THEN
                            dt.errors || jsonb_build_object('name_raw',
                                'This legal unit has no version from ' || lower(l.needs_name_in)
                                || CASE WHEN upper_inf(l.needs_name_in) OR upper(l.needs_name_in) = 'infinity'::date THEN ' on'
                                        ELSE ' to ' || (upper(l.needs_name_in) - 1) END
                                || '. A row reaching it would create the unit there and needs a name. Give the name,'
                                || ' or keep the row within the unit''s existing versions.')
                        WHEN l.legal_unit_id IS NULL AND l.status_id IS NULL AND public.status_assigned_by_default() IS NULL THEN
                            dt.errors || jsonb_build_object('status_code_raw',
                                'A new unit needs a status, and no status is marked as the default. Give the status in the file, or mark a status as the default.')
                        WHEN ('legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL) OR ('sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL) OR ('unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL) THEN
                            (dt.errors - %2$L::TEXT[]) || jsonb_strip_nulls(jsonb_build_object('legal_form_code_raw', CASE WHEN 'legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL THEN 'The legal form ''' || l.legal_form_code || ''' is not a legal form in use. Fix the code, or leave the cell empty to clear the stored legal form (this job clears what a cell leaves empty, "Empty clears").' END) || jsonb_build_object('sector_code_raw', CASE WHEN 'sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN 'The sector ''' || l.sector_code || ''' is not a sector in use. Fix the code, or leave the cell empty to clear the stored sector (this job clears what a cell leaves empty, "Empty clears").' END) || jsonb_build_object('unit_size_code_raw', CASE WHEN 'unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN 'The unit size ''' || l.unit_size_code || ''' is not a unit size in use. Fix the code, or leave the cell empty to clear the stored unit size (this job clears what a cell leaves empty, "Empty clears").' END))
                        ELSE
                            dt.errors - %2$L::TEXT[]
                    END,
            warnings = CASE
                                WHEN l.operation = 'update' OR NULLIF(trim(l.name), '') IS NOT NULL THEN
                                    jsonb_strip_nulls(
                                     (dt.warnings - %3$L::TEXT[]) ||
                                     jsonb_build_object('legal_form_code_raw', CASE WHEN NOT 'legal_form_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL THEN l.legal_form_code ELSE NULL END) ||
                                     jsonb_build_object('sector_code_raw', CASE WHEN NOT 'sector_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN l.sector_code ELSE NULL END) ||
                                     jsonb_build_object('unit_size_code_raw', CASE WHEN NOT 'unit_size_code_raw' = ANY (%5$L::text[]) AND NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN l.unit_size_code ELSE NULL END) ||
                                     jsonb_build_object('birth_date_raw', CASE
                                         WHEN NULLIF(l.birth_date, '') IS NOT NULL AND l.birth_date_error_msg IS NOT NULL THEN l.birth_date
                                         ELSE NULL END) ||
                                     -- STATBUS-580: the birth date is the fact; valid_from is the field to correct.
                                     jsonb_build_object('valid_from_raw', CASE
                                         WHEN l.born_before_timeline THEN
                                             'After the birth date ' || l.resolved_typed_birth_date || ' in the same year. If the unit existed from birth, set valid_from to '
                                             || l.resolved_typed_birth_date || '. Why: history counts the unit as added in ' || to_char(l.valid_from, 'FMMonth YYYY')
                                             || ', not as born, so it is missing from the births of ' || to_char(l.valid_from, 'YYYY') || '.'
                                         ELSE NULL END) ||
                                     jsonb_build_object('death_date_raw', CASE WHEN NULLIF(l.death_date, '') IS NOT NULL AND l.death_date_error_msg IS NOT NULL THEN l.death_date ELSE NULL END)
                                    )
                                ELSE dt.warnings
                            END
        FROM lookups l
        WHERE dt.row_id = l.data_row_id;
    $SQL$,
        v_data_table_name,             -- %1$I
        v_error_keys_to_clear_arr,     -- %2$L
        v_warning_keys_arr,           -- %3$L
        -- dbmsxy: under Empty clears an empty name cell would empty the stored name, which a unit needs.
        v_job.empty_cells = 'upsert' AND EXISTS (
            SELECT 1 FROM public.import_job_column AS jc
             WHERE jc.job_id = v_job.id AND jc.use = 'used' AND jc.data_column = 'name_raw'),  -- %4$L
        -- The columns this job clears (Empty clears): an unknown code in one of them refuses the row.
        import.empty_cell_clear_columns(v_job)  -- %5$L
    );

    BEGIN
        RAISE DEBUG '[Job %] analyse_legal_unit: Updating batch data with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_legal_unit: Updated % rows in batch.', p_job_id, v_update_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_legal_unit: Error during batch update: %', p_job_id, SQLERRM;
        UPDATE public.import_job SET error = jsonb_build_object('analyse_legal_unit_batch_error', SQLERRM)::TEXT, state = 'failed' WHERE id = p_job_id;
        -- Don't re-raise - job is marked as failed
    END;

    -- Unconditionally advance priority for all rows in batch to ensure progress
    v_sql := format('UPDATE public.%1$I dt SET last_completed_priority = %2$L WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L',
                    v_data_table_name, v_step.priority);
    RAISE DEBUG '[Job %] analyse_legal_unit: Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql USING p_batch_seq;

    BEGIN
        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name, v_error_keys_to_clear_arr);
        RAISE DEBUG '[Job %] analyse_legal_unit: Counting errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_legal_unit: Estimated errors in this step for batch: %', p_job_id, v_error_count;
    EXCEPTION WHEN others THEN
        RAISE WARNING '[Job %] analyse_legal_unit: Error during error count: %', p_job_id, SQLERRM;
    END;

    -- Propagate errors to all rows of a new entity if one fails (best-effort)
    BEGIN
        CALL import.propagate_fatal_error_to_entity_batch(p_job_id, v_data_table_name, p_batch_seq, v_error_keys_to_clear_arr, 'analyse_legal_unit');
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_legal_unit: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    -- Resolve primary_for_enterprise conflicts (best-effort)
    BEGIN
        RAISE DEBUG '[Job %] analyse_legal_unit: Resolving primary_for_enterprise conflicts within the batch in %s.', p_job_id, v_data_table_name;
        v_sql := format($$
            WITH BatchPrimaries AS (
                SELECT
                    src.row_id,
                    FIRST_VALUE(src.row_id) OVER (
                        PARTITION BY src.enterprise_id, daterange(src.valid_from, src.valid_until, '[)')
                        ORDER BY src.legal_unit_id ASC NULLS LAST, src.row_id ASC
                    ) as winner_row_id
                FROM public.%1$I src
                WHERE src.batch_seq = $1
                  AND src.primary_for_enterprise = true
                  AND src.enterprise_id IS NOT NULL
            )
            UPDATE public.%1$I dt
            SET primary_for_enterprise = false
            FROM BatchPrimaries bp
            WHERE dt.row_id = bp.row_id
              AND dt.row_id != bp.winner_row_id
              AND dt.primary_for_enterprise = true;
        $$, v_data_table_name);
        RAISE DEBUG '[Job %] analyse_legal_unit: Resolving primary conflicts with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_legal_unit: Non-fatal error during primary conflict resolution: %', p_job_id, SQLERRM;
    END;

    RAISE DEBUG '[Job %] analyse_legal_unit (Batch): Finished analysis for batch.', p_job_id;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.analyse_location(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    v_sql TEXT;
    v_error_json_expr_sql TEXT; -- For dt.error (fatal) - though this step makes them non-fatal
    v_warnings_json_expr_sql TEXT; -- For dt.warnings (non-fatal)
    v_error_keys_to_clear_arr TEXT[];
    v_warning_keys_to_clear_arr TEXT[];
    v_skipped_update_count INT;
    error_message TEXT;
    v_error_condition_sql TEXT; -- For non-fatal warnings
    v_fatal_error_condition_sql TEXT; -- For fatal errors like missing country
    v_fatal_error_json_expr_sql TEXT; -- For fatal error messages
    v_address_present_condition_sql TEXT; -- To check if any address part is present
    v_default_country_id INT; -- Default country from settings for region validation
    -- The country a row states: its country code, else the domestic country its region implies; never
    -- a default (owner 2026-12-02 09:34). Defined once (branch-agnostic), as each call writes both
    -- physical_country_id and postal_country_id.
    v_physical_country_id_expr TEXT;
    v_postal_country_id_expr TEXT;

    -- For coordinate validation
    v_coord_cast_error_json_expr_sql TEXT;
    v_coord_range_error_json_expr_sql TEXT;
    v_postal_coord_present_error_json_expr_sql TEXT := $$'{}'::jsonb$$; -- Default to SQL literal for empty JSONB
    v_coord_invalid_value_json_expr_sql TEXT;
    v_any_coord_error_condition_sql TEXT;
    -- The unit id column of the job's mode, to find the unit's stored location.
    v_unit_id_column TEXT;
    -- What a row asks of the unit's stored location of this step's type (import.location_row_sql).
    v_rule jsonb;
    v_prefix TEXT;
    -- The refusals of the location rules, as SQL over the data row and its lookups.
    v_location_rule_sql TEXT;
    v_location_rule_json_sql TEXT;
    -- An unknown region or country code in a column this job clears (Empty clears) refuses the row.
    v_unknown_cleared_code_sql TEXT;
    v_unknown_cleared_code_json_sql TEXT;
BEGIN
    RAISE DEBUG '[Job %] analyse_location (Batch) for step_code %: Starting analysis for batch_seq %', p_job_id, p_step_code, p_batch_seq;

    -- Load default country from settings for region validation - FAIL FAST if not configured.
    -- This is the foundation for both region-context checks and country defaulting (below).
    SELECT country_id INTO v_default_country_id FROM public.settings LIMIT 1;
    IF v_default_country_id IS NULL THEN
        RAISE EXCEPTION '[Job %] analyse_location: No country_id configured in settings table. System must be configured with a default country before processing location data. Run getting-started setup first.', p_job_id;
    END IF;

    -- Validate that the country_id actually exists in the country table
    IF NOT EXISTS (SELECT 1 FROM public.country WHERE id = v_default_country_id) THEN
        RAISE EXCEPTION '[Job %] analyse_location: Invalid country_id % in settings table. Country does not exist in country table.', p_job_id, v_default_country_id;
    END IF;

    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    -- Find the step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] analyse_location: Step with code % not found in snapshot.', p_job_id, p_step_code;
    END IF;

    RAISE DEBUG '[Job %] analyse_location: Processing for target % (code: %, priority %)', p_job_id, v_step.name, v_step.code, v_step.priority;

    -- Branch-agnostic defaulting expressions for the UPDATE clause. Both branches write
    -- both physical_country_id and postal_country_id (legacy of the unified UPDATE), so
    -- defaulting must reference each column's OWN address-present condition independently.
    v_physical_country_id_expr := format($$
        CASE WHEN l.resolved_physical_country_id IS NULL AND l.resolved_physical_region_id IS NOT NULL
             THEN %1$L::INTEGER
             ELSE l.resolved_physical_country_id
        END
    $$, v_default_country_id);
    v_postal_country_id_expr := format($$
        CASE WHEN l.resolved_postal_country_id IS NULL AND l.resolved_postal_region_id IS NOT NULL
             THEN %1$L::INTEGER
             ELSE l.resolved_postal_country_id
        END
    $$, v_default_country_id);

    IF p_step_code = 'physical_location' THEN
        v_error_keys_to_clear_arr := ARRAY[
            'physical_region_code_raw',
            'physical_country_iso_2_raw',
            'latitude_raw', -- Error key for latitude issues
            'longitude_raw', -- Error key for longitude issues
            'altitude_raw' -- Error key for altitude issues
        ];
        v_warning_keys_to_clear_arr := ARRAY['physical_region_code_raw', 'physical_country_iso_2_raw', 'latitude_raw', 'longitude_raw', 'altitude_raw'];
        v_address_present_condition_sql := $$
            (NULLIF(dt.physical_address_part1_raw, '') IS NOT NULL OR NULLIF(dt.physical_address_part2_raw, '') IS NOT NULL OR NULLIF(dt.physical_address_part3_raw, '') IS NOT NULL OR
             NULLIF(dt.physical_postcode_raw, '') IS NOT NULL OR NULLIF(dt.physical_postplace_raw, '') IS NOT NULL OR NULLIF(dt.physical_region_code_raw, '') IS NOT NULL)
        $$;
        -- Fatal conditions (mutually exclusive on a single row):
        --   (a) Country code supplied + invalid + address present → unprincipled, can't store.
        --   (b) Region supplied + country resolved as foreign → unprincipled (region is domestic-only).
        --   The location rules (import.location_row_sql) are added for both types below.
        v_fatal_error_condition_sql := format($$(
            (%2$s AND NULLIF(dt.physical_country_iso_2_raw, '') IS NOT NULL AND l.resolved_physical_country_id IS NULL)
            OR
            (dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_country_id IS NOT NULL AND l.resolved_physical_country_id IS DISTINCT FROM %1$L)
        )$$, v_default_country_id, v_address_present_condition_sql);
        v_fatal_error_json_expr_sql := format($$
            jsonb_strip_nulls(jsonb_build_object(
                'physical_country_iso_2_raw',
                CASE WHEN (%2$s AND NULLIF(dt.physical_country_iso_2_raw, '') IS NOT NULL AND l.resolved_physical_country_id IS NULL)
                     THEN 'Country is required and must be valid when other physical address details are provided.'
                     ELSE NULL END,
                'physical_region_code_raw',
                CASE WHEN (dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_country_id IS NOT NULL AND l.resolved_physical_country_id IS DISTINCT FROM %1$L)
                     THEN 'Region can only be supplied for the domestic country.'
                     ELSE NULL END
            ))
        $$, v_default_country_id, v_address_present_condition_sql);
        v_error_condition_sql := format($$
            -- Invalid region codes for any country (both domestic and foreign)
            (dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_region_id IS NULL) OR
            -- Missing region warnings for domestic countries: either resolved-as-domestic
            -- or country-defaulted-to-domestic (source NULL + address present). The warning
            -- lives on the field that is actually missing — the region. Country defaulting
            -- itself is silent (regions exist only in the domestic country, so when a region
            -- is supplied the country is implied; when neither is supplied the country
            -- defaults silently and the missing-region warning surfaces below).
            (dt.physical_region_code_raw IS NULL AND (
                (l.resolved_physical_country_id IS NOT DISTINCT FROM %1$L AND l.resolved_physical_country_id IS NOT NULL)
                OR (NULLIF(dt.physical_country_iso_2_raw, '') IS NULL AND %2$s)
            )) OR
            -- Invalid country code without address (no-address case, otherwise fatal handles it).
            (dt.physical_country_iso_2_raw IS NOT NULL AND l.resolved_physical_country_id IS NULL AND NOT (%2$s)) OR
            (dt.latitude_raw IS NOT NULL AND l.latitude_error_msg IS NOT NULL) OR
            (dt.longitude_raw IS NOT NULL AND l.longitude_error_msg IS NOT NULL) OR
            (dt.altitude_raw IS NOT NULL AND l.altitude_error_msg IS NOT NULL)
        $$, v_default_country_id, v_address_present_condition_sql);

        v_warnings_json_expr_sql := format($$
            CASE
                WHEN dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_region_id IS NULL THEN jsonb_build_object('physical_region_code_raw', dt.physical_region_code_raw)  -- Invalid region code
                WHEN dt.physical_region_code_raw IS NULL AND (
                       (l.resolved_physical_country_id IS NOT DISTINCT FROM %1$L AND l.resolved_physical_country_id IS NOT NULL)
                       OR (NULLIF(dt.physical_country_iso_2_raw, '') IS NULL AND %2$s)
                     ) THEN jsonb_build_object('physical_region_code_raw', NULL)  -- Missing region for domestic country (resolved or defaulted)
                ELSE '{}'::jsonb
            END ||
            -- NOTE: no country_defaulted warning. The warning about absence lives on the
            -- region above — that's the actually-missing data. Country defaulting is silent
            -- because the region (when supplied) implies the country.
            CASE WHEN dt.physical_country_iso_2_raw IS NOT NULL AND l.resolved_physical_country_id IS NULL THEN jsonb_build_object('physical_country_iso_2_raw', dt.physical_country_iso_2_raw) ELSE '{}'::jsonb END ||
            CASE WHEN dt.latitude_raw IS NOT NULL AND l.latitude_error_msg IS NOT NULL THEN jsonb_build_object('latitude_raw', dt.latitude_raw) ELSE '{}'::jsonb END ||
            CASE WHEN dt.longitude_raw IS NOT NULL AND l.longitude_error_msg IS NOT NULL THEN jsonb_build_object('longitude_raw', dt.longitude_raw) ELSE '{}'::jsonb END ||
            CASE WHEN dt.altitude_raw IS NOT NULL AND l.altitude_error_msg IS NOT NULL THEN jsonb_build_object('altitude_raw', dt.altitude_raw) ELSE '{}'::jsonb END
        $$, v_default_country_id, v_address_present_condition_sql);

        -- Coordinate error expressions for physical location
        v_coord_cast_error_json_expr_sql := $$
            jsonb_strip_nulls(
                jsonb_build_object('latitude_raw', l.latitude_error_msg) ||
                jsonb_build_object('longitude_raw', l.longitude_error_msg) ||
                jsonb_build_object('altitude_raw', l.altitude_error_msg)
            )
        $$;
        v_coord_range_error_json_expr_sql := $jsonb_expr$
            jsonb_strip_nulls(
                jsonb_build_object('latitude_raw', CASE WHEN l.resolved_typed_latitude IS NOT NULL AND (l.resolved_typed_latitude < -90 OR l.resolved_typed_latitude > 90) THEN format($$Value %1$s out of range. Expected -90 to 90.$$, l.resolved_typed_latitude::TEXT /* %1$s */) ELSE NULL END) ||
                jsonb_build_object('longitude_raw', CASE WHEN l.resolved_typed_longitude IS NOT NULL AND (l.resolved_typed_longitude < -180 OR l.resolved_typed_longitude > 180) THEN format($$Value %1$s out of range. Expected -180 to 180.$$, l.resolved_typed_longitude::TEXT /* %1$s */) ELSE NULL END) ||
                jsonb_build_object('altitude_raw', CASE WHEN l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0 THEN format($$Value %1$s cannot be negative. Expected >= 0.$$, l.resolved_typed_altitude::TEXT /* %1$s */) ELSE NULL END)
            )
        $jsonb_expr$;
        v_coord_invalid_value_json_expr_sql := $$
            jsonb_strip_nulls(
                jsonb_build_object('latitude_raw', CASE WHEN (dt.latitude_raw IS NOT NULL AND l.latitude_error_msg IS NOT NULL) OR (l.resolved_typed_latitude IS NOT NULL AND (l.resolved_typed_latitude < -90 OR l.resolved_typed_latitude > 90)) THEN dt.latitude_raw ELSE NULL END) ||
                jsonb_build_object('longitude_raw', CASE WHEN (dt.longitude_raw IS NOT NULL AND l.longitude_error_msg IS NOT NULL) OR (l.resolved_typed_longitude IS NOT NULL AND (l.resolved_typed_longitude < -180 OR l.resolved_typed_longitude > 180)) THEN dt.longitude_raw ELSE NULL END) ||
                jsonb_build_object('altitude_raw', CASE WHEN (dt.altitude_raw IS NOT NULL AND l.altitude_error_msg IS NOT NULL) OR (l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0) THEN dt.altitude_raw ELSE NULL END)
            )
        $$;
        v_any_coord_error_condition_sql := $$
            (l.latitude_error_msg IS NOT NULL) OR (l.resolved_typed_latitude IS NOT NULL AND (l.resolved_typed_latitude < -90 OR l.resolved_typed_latitude > 90)) OR
            (l.longitude_error_msg IS NOT NULL) OR (l.resolved_typed_longitude IS NOT NULL AND (l.resolved_typed_longitude < -180 OR l.resolved_typed_longitude > 180)) OR
            (l.altitude_error_msg IS NOT NULL) OR (l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0) OR
            ((NULLIF(dt.latitude_raw, '') IS NULL) <> (NULLIF(dt.longitude_raw, '') IS NULL))
        $$;
        -- A point is a pair (location's "coordinates require both latitude and longitude"): a row that
        -- gives one of latitude and longitude without the other is refused on the missing one, so it never
        -- reaches the merge, where it would fail the whole batch.
        v_coord_cast_error_json_expr_sql := v_coord_cast_error_json_expr_sql || $$ || jsonb_strip_nulls(jsonb_build_object(
                'latitude_raw', CASE WHEN NULLIF(dt.latitude_raw, '') IS NULL AND NULLIF(dt.longitude_raw, '') IS NOT NULL
                                     THEN 'A longitude needs its latitude: give both, or neither.' END,
                'longitude_raw', CASE WHEN NULLIF(dt.longitude_raw, '') IS NULL AND NULLIF(dt.latitude_raw, '') IS NOT NULL
                                      THEN 'A latitude needs its longitude: give both, or neither.' END))
        $$;

    ELSIF p_step_code = 'postal_location' THEN
        v_error_keys_to_clear_arr := ARRAY[
            'postal_region_code_raw',
            'postal_country_iso_2_raw'
        ];
        v_warning_keys_to_clear_arr := ARRAY['postal_region_code_raw', 'postal_country_iso_2_raw'];
        v_address_present_condition_sql := $$
            (NULLIF(dt.postal_address_part1_raw, '') IS NOT NULL OR NULLIF(dt.postal_address_part2_raw, '') IS NOT NULL OR NULLIF(dt.postal_address_part3_raw, '') IS NOT NULL OR
             NULLIF(dt.postal_postcode_raw, '') IS NOT NULL OR NULLIF(dt.postal_postplace_raw, '') IS NOT NULL OR NULLIF(dt.postal_region_code_raw, '') IS NOT NULL)
        $$;
        v_fatal_error_condition_sql := format($$(
            (%2$s AND NULLIF(dt.postal_country_iso_2_raw, '') IS NOT NULL AND l.resolved_postal_country_id IS NULL)
            OR
            (dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_country_id IS NOT NULL AND l.resolved_postal_country_id IS DISTINCT FROM %1$L)
        )$$, v_default_country_id, v_address_present_condition_sql);
        v_fatal_error_json_expr_sql := format($$
            jsonb_strip_nulls(jsonb_build_object(
                'postal_country_iso_2_raw',
                CASE WHEN (%2$s AND NULLIF(dt.postal_country_iso_2_raw, '') IS NOT NULL AND l.resolved_postal_country_id IS NULL)
                     THEN 'Country is required and must be valid when other postal address details are provided.'
                     ELSE NULL END,
                'postal_region_code_raw',
                CASE WHEN (dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_country_id IS NOT NULL AND l.resolved_postal_country_id IS DISTINCT FROM %1$L)
                     THEN 'Region can only be supplied for the domestic country.'
                     ELSE NULL END
            ))
        $$, v_default_country_id, v_address_present_condition_sql);
        v_error_condition_sql := format($$
            -- Invalid region codes for any country (both domestic and foreign)
            (dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_region_id IS NULL) OR
            -- NOTE: postal does NOT emit a domestic-NULL-region warning. Region is not required
            -- for postal addresses; absence is a principled state, not missing data.
            -- NOTE: postal does NOT emit a country-defaulted warning either. For a postal address,
            -- "no country" naturally means "domestic" — the default IS the principled valid state,
            -- not missingness. With country defaulting silent (per unified principle) and no
            -- domestic-NULL-region warning, postal stays fully silent for region/country handling.
            -- Invalid country code without address (no-address case, otherwise fatal handles it).
            (dt.postal_country_iso_2_raw IS NOT NULL AND l.resolved_postal_country_id IS NULL AND NOT (%2$s))
        $$, v_default_country_id, v_address_present_condition_sql);

        v_warnings_json_expr_sql := format($$
            CASE
                WHEN dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_region_id IS NULL THEN jsonb_build_object('postal_region_code_raw', dt.postal_region_code_raw)  -- Invalid region code
                -- NOTE: no domestic-NULL-region warning for postal; absence is principled.
                ELSE '{}'::jsonb
            END ||
            -- NOTE: no country-defaulted warning emission for postal either. The WRITE still
            -- defaults to settings.country_id via v_postal_country_id_expr; the defaulting
            -- is silent because absent-country-on-postal IS the principled valid state.
            CASE WHEN dt.postal_country_iso_2_raw IS NOT NULL AND l.resolved_postal_country_id IS NULL THEN jsonb_build_object('postal_country_iso_2_raw', dt.postal_country_iso_2_raw) ELSE '{}'::jsonb END
        $$, v_default_country_id, v_address_present_condition_sql);

        -- A postal address carries no position (public.location's
        -- postal_locations_cannot_have_coordinates): the postal step takes no
        -- coordinate columns, so it has no coordinate errors.
        v_coord_cast_error_json_expr_sql := $$'{}'::jsonb$$;
        v_coord_range_error_json_expr_sql := $$'{}'::jsonb$$;
        v_coord_invalid_value_json_expr_sql := $$'{}'::jsonb$$;
        v_any_coord_error_condition_sql := $$false$$;

    ELSE
        RAISE EXCEPTION '[Job %] analyse_location: Invalid p_step_code provided: %. Expected ''physical_location'' or ''postal_location''.', p_job_id, p_step_code;
    END IF;

    -- dbmsxy 1b, the location rules (owner 2026-12-02 09:34), as import.process_location applies them:
    -- a row that would add a stretch of location must state its country, by its country code or a
    -- region (a region implies the domestic country; there is no default); under Empty clears the
    -- country can't be emptied while other values stay; a region for a location stored abroad needs
    -- the country too. Each refuses the row, naming the columns.
    v_prefix := replace(p_step_code, '_location', '');
    v_rule := import.location_row_sql(v_job, p_step_code, 'bd');
    v_location_rule_sql := '(l.needs_country OR l.country_emptied OR l.region_abroad)';
    v_location_rule_json_sql := format($$jsonb_strip_nulls(jsonb_build_object(%1$L,
        CASE WHEN l.needs_country THEN %2$L
             WHEN l.country_emptied THEN %3$L
             WHEN l.region_abroad THEN %4$L END))$$,
        v_prefix || '_country_iso_2_raw' /* %1$L */,
        format('This row adds a %1$s location for a period the unit has none, which needs its country: give %1$s_country_iso_2 or %1$s_region_code.', v_prefix) /* %2$L */,
        format('The country can''t be emptied: give %1$s_country_iso_2 or %1$s_region_code, or empty every column of the %1$s location to remove it.', v_prefix) /* %3$L */,
        format('The %1$s location is stored in another country: give %1$s_country_iso_2 with the region.', v_prefix) /* %4$L */);
    v_fatal_error_condition_sql := format('(%s OR %s)', v_fatal_error_condition_sql, v_location_rule_sql);
    -- The specific refusals above (an unknown country, a region abroad) name the cell to fix, so they win
    -- over the rule's message on the same column.
    v_fatal_error_json_expr_sql := format('(CASE WHEN %2$s THEN %3$s ELSE ''{}''::jsonb END || %1$s)',
                                          v_fatal_error_json_expr_sql, v_location_rule_sql, v_location_rule_json_sql);

    -- dbmsxy 1b: an unknown region or country code under Empty clears refuses the row (owner
    -- 2026-12-01 22:02): the merge would clear the stored region or country because of a typo. Under
    -- Empty keeps it is a warning (v_error_condition_sql). The columns a job clears are
    -- import.empty_cell_clear_columns.
    v_unknown_cleared_code_sql := format($$(
        (%1$L::boolean AND NULLIF(dt.%3$I, '') IS NOT NULL AND l.%5$I IS NULL)
        OR (%2$L::boolean AND NULLIF(dt.%4$I, '') IS NOT NULL AND l.%6$I IS NULL)
    )$$,
        replace(p_step_code, '_location', '') || '_region_code_raw' = ANY (import.empty_cell_clear_columns(v_job)),
        replace(p_step_code, '_location', '') || '_country_iso_2_raw' = ANY (import.empty_cell_clear_columns(v_job)),
        replace(p_step_code, '_location', '') || '_region_code_raw',
        replace(p_step_code, '_location', '') || '_country_iso_2_raw',
        'resolved_' || replace(p_step_code, '_location', '') || '_region_id',
        'resolved_' || replace(p_step_code, '_location', '') || '_country_id');
    v_unknown_cleared_code_json_sql := format($$jsonb_strip_nulls(jsonb_build_object(
        %3$L, CASE WHEN %1$L::boolean AND NULLIF(dt.%3$I, '') IS NOT NULL AND l.%5$I IS NULL
                   THEN 'The region ''' || dt.%3$I || ''' is not a region in use. Fix the code, or leave the cell empty to clear the stored region (this job clears what a cell leaves empty, "Empty clears").' END,
        %4$L, CASE WHEN %2$L::boolean AND NULLIF(dt.%4$I, '') IS NOT NULL AND l.%6$I IS NULL
                   THEN 'The country ''' || dt.%4$I || ''' is not a country in use. Fix the code, or leave the cell empty to clear the stored country (this job clears what a cell leaves empty, "Empty clears").' END))$$,
        replace(p_step_code, '_location', '') || '_region_code_raw' = ANY (import.empty_cell_clear_columns(v_job)),
        replace(p_step_code, '_location', '') || '_country_iso_2_raw' = ANY (import.empty_cell_clear_columns(v_job)),
        replace(p_step_code, '_location', '') || '_region_code_raw',
        replace(p_step_code, '_location', '') || '_country_iso_2_raw',
        'resolved_' || replace(p_step_code, '_location', '') || '_region_id',
        'resolved_' || replace(p_step_code, '_location', '') || '_country_id');

    -- Step 1: Materialize the batch data into a temp table for performance.
    -- The unit id of the job's mode finds the unit's stored location (import.location_row_sql).
    v_unit_id_column := CASE (v_job.definition_snapshot->'import_definition'->>'mode')
        WHEN 'legal_unit' THEN 'legal_unit_id' ELSE 'establishment_id' END;
    IF to_regclass('pg_temp.t_batch_data') IS NOT NULL THEN DROP TABLE t_batch_data; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_batch_data ON COMMIT DROP AS
        SELECT
            dt.row_id,
            dt.physical_region_code_raw, dt.physical_country_iso_2_raw,
            dt.postal_region_code_raw, dt.postal_country_iso_2_raw,
            dt.latitude_raw, dt.longitude_raw, dt.altitude_raw,
            dt.%3$I_address_part1_raw, dt.%3$I_address_part2_raw, dt.%3$I_address_part3_raw,
            dt.%3$I_postcode_raw, dt.%3$I_postplace_raw,
            dt.valid_from, dt.valid_until, dt.%2$I
        FROM %1$I dt
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip';
    $$, v_data_table_name /* %1$I */, v_unit_id_column /* %2$I */, v_prefix /* %3$I */);
    EXECUTE v_sql USING p_batch_seq;

    ANALYZE t_batch_data;

    -- Step 2: Resolve all distinct codes and numerics from the batch in separate temp tables.
    IF to_regclass('pg_temp.t_resolved_codes') IS NOT NULL THEN DROP TABLE t_resolved_codes; END IF;
    CREATE TEMP TABLE t_resolved_codes ON COMMIT DROP AS
    WITH distinct_codes AS (
        SELECT physical_region_code_raw AS code, 'region' AS type FROM t_batch_data WHERE NULLIF(physical_region_code_raw, '') IS NOT NULL
        UNION SELECT physical_country_iso_2_raw AS code, 'country' AS type FROM t_batch_data WHERE NULLIF(physical_country_iso_2_raw, '') IS NOT NULL
        UNION SELECT postal_region_code_raw AS code, 'region' AS type FROM t_batch_data WHERE NULLIF(postal_region_code_raw, '') IS NOT NULL
        UNION SELECT postal_country_iso_2_raw AS code, 'country' AS type FROM t_batch_data WHERE NULLIF(postal_country_iso_2_raw, '') IS NOT NULL
    )
    SELECT dc.code, dc.type, COALESCE(r.id, c.id) as resolved_id
    FROM distinct_codes dc
    LEFT JOIN public.region r ON dc.type = 'region' AND dc.code = r.code
    LEFT JOIN public.country c ON dc.type = 'country' AND dc.code = c.iso_2;

    IF to_regclass('pg_temp.t_resolved_numerics') IS NOT NULL THEN DROP TABLE t_resolved_numerics; END IF;
    CREATE TEMP TABLE t_resolved_numerics ON COMMIT DROP AS
    WITH distinct_numerics AS (
        SELECT latitude_raw AS num_string, 'NUMERIC(9,6)' AS num_type FROM t_batch_data WHERE NULLIF(latitude_raw, '') IS NOT NULL
        UNION SELECT longitude_raw AS num_string, 'NUMERIC(9,6)' AS num_type FROM t_batch_data WHERE NULLIF(longitude_raw, '') IS NOT NULL
        UNION SELECT altitude_raw AS num_string, 'NUMERIC(6,1)' AS num_type FROM t_batch_data WHERE NULLIF(altitude_raw, '') IS NOT NULL
    )
    SELECT
        dn.num_string, dn.num_type,
        cast_result.p_value, cast_result.p_error_message
    FROM distinct_numerics dn
    LEFT JOIN LATERAL import.try_cast_to_numeric_specific(dn.num_string, dn.num_type) AS cast_result ON TRUE;

    ANALYZE t_resolved_codes;
    ANALYZE t_resolved_numerics;

    v_sql := format($SQL$
        WITH
        lookups AS (
            SELECT
                bd.row_id AS data_row_id,
                -- Enhanced region resolution: always look for region by code, but validate context later
                (SELECT r.id FROM public.region r WHERE r.code = bd.physical_region_code_raw AND r.version_id = (SELECT region_version_id FROM public.settings LIMIT 1)) as resolved_physical_region_id,
                phys_c.resolved_id as resolved_physical_country_id,
                -- Enhanced region resolution: always look for region by code, but validate context later
                (SELECT r.id FROM public.region r WHERE r.code = bd.postal_region_code_raw AND r.version_id = (SELECT region_version_id FROM public.settings LIMIT 1)) as resolved_postal_region_id,
                post_c.resolved_id as resolved_postal_country_id,
                phys_lat.p_value as resolved_typed_latitude,
                phys_lat.p_error_message as latitude_error_msg,
                phys_lon.p_value as resolved_typed_longitude,
                phys_lon.p_error_message as longitude_error_msg,
                phys_alt.p_value as resolved_typed_altitude,
                phys_alt.p_error_message as altitude_error_msg,
                -- The location rules over the unit's stored location of this type (import.location_row_sql).
                (%20$s) AS needs_country,
                (%21$s) AS country_emptied,
                (%22$s) AS region_abroad
            FROM t_batch_data bd
            LEFT JOIN LATERAL %23$s AS s ON true
            LEFT JOIN t_resolved_codes phys_c ON bd.physical_country_iso_2_raw = phys_c.code AND phys_c.type = 'country'
            LEFT JOIN t_resolved_codes post_c ON bd.postal_country_iso_2_raw = post_c.code AND post_c.type = 'country'
            LEFT JOIN t_resolved_numerics phys_lat ON bd.latitude_raw = phys_lat.num_string AND phys_lat.num_type = 'NUMERIC(9,6)'
            LEFT JOIN t_resolved_numerics phys_lon ON bd.longitude_raw = phys_lon.num_string AND phys_lon.num_type = 'NUMERIC(9,6)'
            LEFT JOIN t_resolved_numerics phys_alt ON bd.altitude_raw = phys_alt.num_string AND phys_alt.num_type = 'NUMERIC(6,1)'
        )
        UPDATE public.%1$I dt SET
            physical_address_part1 = NULLIF(dt.physical_address_part1_raw, ''),
            physical_address_part2 = NULLIF(dt.physical_address_part2_raw, ''),
            physical_address_part3 = NULLIF(dt.physical_address_part3_raw, ''),
            physical_postcode = NULLIF(dt.physical_postcode_raw, ''),
            physical_postplace = NULLIF(dt.physical_postplace_raw, ''),
            physical_region_id = l.resolved_physical_region_id,
            physical_country_id = %15$s,
            latitude = l.resolved_typed_latitude,
            longitude = l.resolved_typed_longitude,
            altitude = l.resolved_typed_altitude,
            postal_address_part1 = NULLIF(dt.postal_address_part1_raw, ''),
            postal_address_part2 = NULLIF(dt.postal_address_part2_raw, ''),
            postal_address_part3 = NULLIF(dt.postal_address_part3_raw, ''),
            postal_postcode = NULLIF(dt.postal_postcode_raw, ''),
            postal_postplace = NULLIF(dt.postal_postplace_raw, ''),
            postal_region_id = l.resolved_postal_region_id,
            postal_country_id = %16$s,
            action = CASE
                        WHEN (%6$s) OR (%10$s) OR (%18$s) THEN 'skip'::public.import_row_action_type -- Fatal error: set action to skip
                        ELSE dt.action -- Preserve existing action otherwise
                     END,
            state = CASE
                        WHEN (%6$s) OR (%10$s) OR (%18$s) THEN 'error'::public.import_data_state -- Fatal country error, any coordinate error, or an unknown code the job would clear
                        ELSE 'analysing'::public.import_data_state
                    END,
            errors = jsonb_strip_nulls(
                        (dt.errors - %3$L::text[]) -- Start with existing errors, clearing old ones for this step
                        || CASE WHEN (%6$s) THEN (%7$s) ELSE '{}'::jsonb END -- Add Fatal country/region error message
                        || (%11$s) -- Add Coordinate cast error messages
                        || (%12$s) -- Add Coordinate range error messages
                        || (%13$s) -- Add Postal coordinate present error message
                        || (%19$s) -- An unknown region or country code the job would clear
                    ),
            warnings = (
                        (dt.warnings - %8$L::text[]) -- Start with existing warnings, clearing old ones for this step
                        || CASE WHEN (%4$s) AND NOT ((%6$s) OR (%10$s) OR (%18$s)) THEN (%5$s) ELSE '{}'::jsonb END -- Add Non-fatal region/country codes (if no fatal/coord error)
                        || CASE WHEN (%10$s) THEN jsonb_strip_nulls(%14$s) ELSE '{}'::jsonb END -- Add Original invalid coordinate values (strip nulls here)
                    ),
            last_completed_priority = %9$L::INTEGER -- Always v_step.priority
        FROM lookups l
        WHERE dt.row_id = l.data_row_id;
    $SQL$,
        v_data_table_name,                          /* %1$I (target table) */
        v_default_country_id,                       /* %2$L (default country for region resolution) */
        v_error_keys_to_clear_arr,                  /* %3$L (for clearing error keys) */
        v_error_condition_sql,                      /* %4$s (non-fatal region/country error condition) */
        v_warnings_json_expr_sql,                   /* %5$s (for adding non-fatal region/country warnings) */
        v_fatal_error_condition_sql,                /* %6$s (fatal country/region error condition) */
        v_fatal_error_json_expr_sql,                /* %7$s (for adding fatal country/region error message) */
        v_warning_keys_to_clear_arr,                /* %8$L (for clearing warnings keys) */
        v_step.priority,                            /* %9$L (for last_completed_priority) */
        v_any_coord_error_condition_sql,            /* %10$s (any coordinate error condition) */
        v_coord_cast_error_json_expr_sql,           /* %11$s (coordinate cast error JSON) */
        v_coord_range_error_json_expr_sql,          /* %12$s (coordinate range error JSON) */
        v_postal_coord_present_error_json_expr_sql, /* %13$s (postal has coords error JSON) */
        v_coord_invalid_value_json_expr_sql,        /* %14$s (original invalid coordinate values JSON) */
        v_physical_country_id_expr,                 /* %15$s (physical_country_id with default fallback) */
        v_postal_country_id_expr,                   /* %16$s (postal_country_id with default fallback) */
        v_unit_id_column,                           /* %17$I (the unit id column of the job's mode) */
        v_unknown_cleared_code_sql,                 /* %18$s (an unknown code in a column the job clears) */
        v_unknown_cleared_code_json_sql,            /* %19$s (the error naming it) */
        v_rule->>'needs_country',                   /* %20$s (a new stretch without a country) */
        v_rule->>'country_emptied',                 /* %21$s (an emptied country, values left) */
        v_rule->>'region_abroad',                   /* %22$s (a region for a location stored abroad) */
        COALESCE(v_rule->>'stored', '(SELECT NULL::integer AS id)') /* %23$s (the unit's stored location) */
    );

    RAISE DEBUG '[Job %] analyse_location: Single-pass batch update for non-skipped rows for step %: %', p_job_id, p_step_code, v_sql;

    BEGIN
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_location: Updated % non-skipped rows in single pass for step %.', p_job_id, v_update_count, p_step_code;

        -- Unconditionally advance priority for all rows in batch to ensure progress
        v_sql := format($$
            UPDATE public.%1$I dt SET
                last_completed_priority = %2$L
            WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L;
        $$, v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
        RAISE DEBUG '[Job %] analyse_location: Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_skipped_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_location: Advanced last_completed_priority for % total rows in batch for step %.', p_job_id, v_skipped_update_count, p_step_code;

        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name /* %1$I */, v_error_keys_to_clear_arr /* %2$L */);
        RAISE DEBUG '[Job %] analyse_location: Counting errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql
        INTO v_error_count
        USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_location: Estimated errors in this step for batch: %', p_job_id, v_error_count;

    EXCEPTION
        WHEN PROGRAM_LIMIT_EXCEEDED THEN -- e.g. statement too complex, or other similar limit errors
            error_message := SQLERRM;
            RAISE WARNING '[Job %] analyse_location: Program limit exceeded during single-pass batch update for step %: %. SQLSTATE: %', p_job_id, p_step_code, error_message, SQLSTATE;
            -- Fallback or simplified error marking might be needed here if the main query is too complex
            UPDATE public.import_job
            SET error = jsonb_build_object('analyse_location_error', format($$Program limit error for step %1$s: %2$s$$, p_step_code /* %1$s */, error_message /* %2$s */))::TEXT,
                state = 'failed'
            WHERE id = p_job_id;
            -- Don't re-throw - job is marked as failed
        WHEN OTHERS THEN
            error_message := SQLERRM;
            RAISE WARNING '[Job %] analyse_location: Unexpected error during single-pass batch update for step %: %. SQLSTATE: %', p_job_id, p_step_code, error_message, SQLSTATE;
            -- Attempt to mark individual data rows as error (best effort)
            BEGIN
                v_sql := format($$
                    UPDATE public.%1$I dt SET
                        state = %2$L,
                        errors = dt.errors || jsonb_build_object('location_batch_error', 'Unexpected error during update for step %3$s: ' || %4$L),
                        last_completed_priority = dt.last_completed_priority -- Do not advance priority on unexpected error, use existing LCP
                    WHERE dt.batch_seq = $1;
                $$, v_data_table_name /* %1$I */, 'error'::public.import_data_state /* %2$L */, p_step_code /* %3$s */, error_message /* %4$L */);
                RAISE DEBUG '[Job %] analyse_location: Marking rows as error in exception handler with SQL: %', p_job_id, v_sql;
                EXECUTE v_sql USING p_batch_seq;
            EXCEPTION WHEN OTHERS THEN
                RAISE WARNING '[Job %] analyse_location: Could not mark individual data rows as error after unexpected error: %', p_job_id, SQLERRM;
            END;
            -- Mark the job as failed
            UPDATE public.import_job
            SET error = jsonb_build_object('analyse_location_error', format($SQL$Unexpected error for step %1$s: %2$s$SQL$, p_step_code /* %1$s */, error_message /* %2$s */))::TEXT,
                state = 'failed'
            WHERE id = p_job_id;
            RAISE DEBUG '[Job %] analyse_location: Marked job as failed due to unexpected error for step %: %', p_job_id, p_step_code, error_message;
            -- Don't re-throw - job is marked as failed
    END;

    -- Propagate errors to all rows of a new entity if one fails (best-effort)
    BEGIN
        CALL import.propagate_fatal_error_to_entity_batch(p_job_id, v_data_table_name, p_batch_seq, v_error_keys_to_clear_arr, p_step_code);
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_location: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    RAISE DEBUG '[Job %] analyse_location (Batch): Finished analysis for batch for step %. Errors newly marked in this step: %', p_job_id, p_step_code, v_error_count;
END;
$procedure$
;

CREATE OR REPLACE FUNCTION import.count_empty_cells_cleared(job import_job)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_mode public.import_mode := (job.definition_snapshot->'import_definition'->>'mode')::public.import_mode;
    v_target regclass;
    v_id_column text;
    v_clear_raw text[] := import.empty_cell_clear_columns(job);
    v_parts text;
    v_count integer;
BEGIN
    IF v_mode = 'legal_unit' THEN
        v_target := 'public.legal_unit'; v_id_column := 'legal_unit_id';
    ELSIF v_mode IN ('establishment_formal', 'establishment_informal') THEN
        v_target := 'public.establishment'; v_id_column := 'establishment_id';
    ELSE
        RETURN 0;
    END IF;

    SELECT string_agg(format($$
        SELECT count(*) FROM public.%1$I AS dt
         WHERE dt.action = 'use' AND dt.%2$I IS NOT NULL AND %3$s
           AND EXISTS (SELECT 1 FROM %4$s AS u
                        WHERE u.id = dt.%2$I AND u.%5$I IS NOT NULL
                          AND public.from_until_overlaps(u.valid_from, u.valid_until, dt.valid_from, dt.valid_until))$$,
            job.data_table_name /* %1$I */, v_id_column /* %2$I */,
            (SELECT string_agg(format('dt.%I IS NULL', r), ' AND ') FROM jsonb_array_elements_text(c.value) AS r) /* %3$s */,
            v_target /* %4$s */, c.key /* %5$I */), ' UNION ALL ')
      INTO v_parts
      FROM jsonb_each(import.clearable_unit_columns(v_target)) AS c
     WHERE EXISTS (SELECT 1 FROM jsonb_array_elements_text(c.value) AS r WHERE r = ANY (v_clear_raw));

    v_count := 0;
    IF v_parts IS NOT NULL THEN
        EXECUTE format('SELECT COALESCE(sum(n), 0)::integer FROM (%s) AS parts(n)', v_parts) INTO v_count;
    END IF;

    -- dbmsxy 1b: an empty status cell under Empty clears returns the unit to the default status, as an
    -- insert without the column would (owner 2026-12-01 15:25): counted where the unit's stored status
    -- differs from the default during the row's period.
    IF 'status_code_raw' = ANY (v_clear_raw) THEN
        EXECUTE format($$
            SELECT %3$s + count(*)::integer FROM public.%1$I AS dt
             WHERE dt.action = 'use' AND dt.%2$I IS NOT NULL AND dt.status_code_raw IS NULL
               AND EXISTS (SELECT 1 FROM %4$s AS u
                            WHERE u.id = dt.%2$I AND u.status_id IS DISTINCT FROM public.status_assigned_by_default()
                              AND public.from_until_overlaps(u.valid_from, u.valid_until, dt.valid_from, dt.valid_until))$$,
            job.data_table_name /* %1$I */, v_id_column /* %2$I */, v_count /* %3$s */, v_target /* %4$s */)
        INTO v_count;
    END IF;

    -- dbmsxy: and the stored location values a blank cell clears (import.process_location's second
    -- pass): per location type and clearable column the job clears, a blank in a row where the
    -- unit's location of that type holds a value during the row's period. The country is never cleared.
    SELECT string_agg(format($$
        SELECT count(*) FROM public.%1$I AS dt
         WHERE dt.action = 'use' AND dt.%2$I IS NOT NULL AND dt.%3$I IS NULL
           AND EXISTS (SELECT 1 FROM public.location AS l
                        WHERE l.%2$I = dt.%2$I AND l.type = %4$L::public.location_type AND l.%5$I IS NOT NULL
                          AND public.from_until_overlaps(l.valid_from, l.valid_until, dt.valid_from, dt.valid_until))$$,
            job.data_table_name /* %1$I */, v_id_column /* %2$I */, c.raw /* %3$I */, c.type /* %4$L */, c.col /* %5$I */), ' UNION ALL ')
      INTO v_parts
      FROM (VALUES
              ('physical', 'address_part1', 'physical_address_part1_raw'), ('physical', 'address_part2', 'physical_address_part2_raw'),
              ('physical', 'address_part3', 'physical_address_part3_raw'), ('physical', 'postcode', 'physical_postcode_raw'),
              ('physical', 'postplace', 'physical_postplace_raw'), ('physical', 'region_id', 'physical_region_code_raw'),
              ('physical', 'latitude', 'latitude_raw'), ('physical', 'longitude', 'longitude_raw'), ('physical', 'altitude', 'altitude_raw'),
              ('postal', 'address_part1', 'postal_address_part1_raw'), ('postal', 'address_part2', 'postal_address_part2_raw'),
              ('postal', 'address_part3', 'postal_address_part3_raw'), ('postal', 'postcode', 'postal_postcode_raw'),
              ('postal', 'postplace', 'postal_postplace_raw'), ('postal', 'region_id', 'postal_region_code_raw')
           ) AS c(type, col, raw)
     WHERE c.raw = ANY (v_clear_raw);
    IF v_parts IS NOT NULL THEN
        EXECUTE format('SELECT %s + COALESCE(sum(n), 0)::integer FROM (%s) AS parts(n)', v_count, v_parts) INTO v_count;
    END IF;
    RETURN v_count;
END;
$function$
;

CREATE OR REPLACE FUNCTION import.empty_cell_clear_columns(job import_job)
 RETURNS text[]
 LANGUAGE sql
 STABLE
AS $function$
    SELECT CASE job.empty_cells
        WHEN 'patch' THEN ARRAY[]::text[]
        WHEN 'upsert' THEN (
            SELECT COALESCE(array_agg(DISTINCT jc.data_column), ARRAY[]::text[])
              FROM public.import_job_column AS jc
             WHERE jc.job_id = job.id AND jc.use = 'used')
    END;
$function$
;

CREATE OR REPLACE FUNCTION import.clearable_unit_columns(p_target regclass)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT CASE p_target
        WHEN 'public.legal_unit'::regclass THEN jsonb_build_object(
            'birth_date', jsonb_build_array('birth_date_raw'),
            'death_date', jsonb_build_array('death_date_raw'),
            'sector_id', jsonb_build_array('sector_code_raw'),
            'unit_size_id', jsonb_build_array('unit_size_code_raw'),
            'legal_form_id', jsonb_build_array('legal_form_code_raw'),
            'data_source_id', jsonb_build_array('data_source_code_raw'))
        WHEN 'public.establishment'::regclass THEN jsonb_build_object(
            'birth_date', jsonb_build_array('birth_date_raw'),
            'death_date', jsonb_build_array('death_date_raw'),
            'sector_id', jsonb_build_array('sector_code_raw'),
            'unit_size_id', jsonb_build_array('unit_size_code_raw'),
            'data_source_id', jsonb_build_array('data_source_code_raw'))
    END;
$function$
;

CREATE OR REPLACE FUNCTION import.patch_source_column(p_column text, p_id_column text, p_raw_columns text[], p_listed text[])
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
    -- A payload column of the unit merge, or nothing when the file gives none of its raw columns:
    -- a column absent from the merge source is untouched (its stored value stays, and a stretch the
    -- merge adds takes the column default). A new unit (no id yet) takes the analysed value.
    SELECT CASE WHEN EXISTS (SELECT 1 FROM unnest(p_raw_columns) AS r WHERE r = ANY (p_listed))
                THEN format('dt.%1$I', p_column)
           END;
$function$
;

DROP FUNCTION import.columns_whose_empty_cell_clears(public.import_job);
DROP FUNCTION import.payload_column_if_file_gives(text, text, text[], text[]);

COMMENT ON FUNCTION import.clearable_unit_columns(regclass) IS 'The columns of a unit table (legal_unit, establishment) a blank cell may clear, with the raw data-table columns that fill each. Name, status and the unit''s links are required and absent, so they are never cleared.';
COMMENT ON FUNCTION import.count_empty_cells_cleared(import_job) IS 'How many stored values of existing units the job clears: per data row and clearable column (import.clearable_unit_columns) the job chose to clear, a blank cell where the unit holds a value during the row''s period. Stored in import_job.empty_cells_cleared_count when analysis completes.';
COMMENT ON FUNCTION import.empty_cell_clear_columns(import_job) IS 'The *_raw data-table columns whose empty cell clears the stored value of an existing unit, per import_job.empty_cells: none for patch, the data column of every used column of the file (public.import_job_column) for upsert.';

END;
