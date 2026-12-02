-- An import whose job clears empty cells (Empty clears) and whose file has an empty region cell
-- cleared the location's region but kept its region version, which location_region_version_consistency
-- refuses, so the whole batch failed. The clear pass clears the region version with the region.
BEGIN;

CREATE OR REPLACE PROCEDURE import.process_location(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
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
    -- dbmsxy: the *_raw columns the job gives values for (import.listed_raw_columns), the ones whose
    -- blank cell clears a stored value (import.empty_cell_clear_columns), and per payload column of
    -- this location type the raw columns that fill it.
    v_listed text[];
    v_clear_raw text[];
    v_prefix text;
    v_columns jsonb;
    v_payload text;
    v_gives text;
    v_clear_select text;
    v_clear_blank text;
    v_stored text;
BEGIN
    RAISE DEBUG '[Job %] process_location (Batch) for step_code %: Starting operation for batch_seq %', p_job_id, p_step_code, p_batch_seq;

    -- Get job details
    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    SELECT * INTO v_definition FROM jsonb_populate_record(NULL::public.import_definition, v_job.definition_snapshot->'import_definition');
    IF v_definition IS NULL THEN RAISE EXCEPTION '[Job %] Failed to load import_definition from snapshot', p_job_id; END IF;

    -- Get step details
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] process_location: Step with code % not found in snapshot.', p_job_id, p_step_code; END IF;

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
        RAISE EXCEPTION '[Job %] process_location: Unhandled job mode % for unit ID selection.', p_job_id, v_job_mode;
    END IF;

    -- dbmsxy: the source view writes only what the job's file gives (its used columns, public.import_job_column),
    -- as for units (import.process_legal_unit). A location the unit already has (found by its natural
    -- key: the unit and the location type) takes a value only where a listed raw column of it has a
    -- value in the row; elsewhere NULL, which the PATCH merge keeps as stored. A row whose listed
    -- columns give this location nothing takes no part. A new location takes the analysed values,
    -- its country included (import.analyse_location defaults it to the installation's).
    IF p_step_code NOT IN ('physical_location', 'postal_location') THEN
        RAISE EXCEPTION '[Job %] process_location: Invalid step_code %.', p_job_id, p_step_code;
    END IF;
    v_source_view_name := 'temp_loc_source_view_' || p_step_code;
    v_prefix := CASE p_step_code WHEN 'physical_location' THEN 'physical' ELSE 'postal' END;
    v_listed := import.listed_raw_columns(v_job);
    v_clear_raw := import.empty_cell_clear_columns(v_job);
    -- Each payload column of the location: the data-table column with its analysed value, and the
    -- raw data-table columns that fill it.
    v_columns := jsonb_build_object(
        'address_part1', jsonb_build_array(v_prefix || '_address_part1', v_prefix || '_address_part1_raw'),
        'address_part2', jsonb_build_array(v_prefix || '_address_part2', v_prefix || '_address_part2_raw'),
        'address_part3', jsonb_build_array(v_prefix || '_address_part3', v_prefix || '_address_part3_raw'),
        'postcode', jsonb_build_array(v_prefix || '_postcode', v_prefix || '_postcode_raw'),
        'postplace', jsonb_build_array(v_prefix || '_postplace', v_prefix || '_postplace_raw'),
        'region_id', jsonb_build_array(v_prefix || '_region_id', v_prefix || '_region_code_raw'),
        'country_id', jsonb_build_array(v_prefix || '_country_id', v_prefix || '_country_iso_2_raw'))
        || CASE WHEN p_step_code = 'physical_location' THEN jsonb_build_object(
        'latitude', jsonb_build_array('latitude', 'latitude_raw'),
        'longitude', jsonb_build_array('longitude', 'longitude_raw'),
        'altitude', jsonb_build_array('altitude', 'altitude_raw')) ELSE '{}'::jsonb END;
    -- Per column: the analysed value for a new location, or where its raw column is listed and has a
    -- value in the row; NULL (keep) otherwise. Like import.patch_source_column, keyed on whether the
    -- unit already has this location instead of on a unit id. The stored location is found by a
    -- scalar subquery on the natural key (the unit and the type), which keeps the view updatable
    -- for the merge's feedback. The lookup is an equality on the unit's own column and IS NULL on the
    -- other, which the partial indexes (type, legal_unit_id) and (type, establishment_id) answer
    -- (98gg49: IS NOT DISTINCT FROM on both read every location for every row).
    v_stored := format('(SELECT l.id FROM public.location AS l WHERE l.type = %1$L::public.location_type'
                       ' AND l.%2$I = dt.%2$I AND l.%3$I IS NULL LIMIT 1)',
                       v_prefix,
                       CASE WHEN v_job_mode = 'legal_unit' THEN 'legal_unit_id' ELSE 'establishment_id' END,
                       CASE WHEN v_job_mode = 'legal_unit' THEN 'establishment_id' ELSE 'legal_unit_id' END);
    SELECT string_agg(format('CASE WHEN %4$s IS NULL%1$s THEN dt.%2$I END AS %3$I',
               CASE WHEN (c.value->>1) = ANY (v_listed) THEN format(' OR dt.%I IS NOT NULL', c.value->>1) ELSE '' END,
               c.value->>0, c.key, v_stored), ', ' ORDER BY c.key),
           -- The row gives this location something: a listed raw column of it has a value.
           COALESCE(string_agg(format('dt.%I IS NOT NULL', c.value->>1), ' OR ' ORDER BY c.key)
                    FILTER (WHERE (c.value->>1) = ANY (v_listed)), 'false')
      INTO v_payload, v_gives
      FROM jsonb_each(v_columns) AS c;

    v_sql := format($$
        CREATE OR REPLACE TEMP VIEW %1$I AS
        SELECT
            dt.row_id,
            dt.founding_row_id,
            dt.%6$I AS id,
            %2$s AS legal_unit_id,
            %3$s AS establishment_id,
            %7$L::public.location_type AS type,
            dt.valid_from,
            dt.valid_to,
            dt.valid_until,
            %8$s,
            (SELECT r.version_id FROM public.region r WHERE r.id = dt.%9$I) AS region_version_id,
            %10$s
            dt.data_source_id,
            dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
            dt.errors, dt.merge_status
        FROM public.%4$I dt
        WHERE dt.batch_seq = %5$L
          AND dt.action = 'use'
          AND (%11$s)
          AND (%13$s IS NOT NULL OR dt.%12$I IS NOT NULL);
    $$,
        v_source_view_name,           /* %1$I */
        v_select_lu_id_expr,          /* %2$s */
        v_select_est_id_expr,         /* %3$s */
        v_data_table_name,            /* %4$I */
        p_batch_seq,                  /* %5$L */
        v_prefix || '_location_id',   /* %6$I */
        v_prefix,                     /* %7$L */
        v_payload,                    /* %8$s */
        v_prefix || '_region_id',     /* %9$I */
        -- A postal address has no position.
        CASE WHEN p_step_code = 'postal_location'
             THEN 'NULL::numeric(9,6) AS latitude, NULL::numeric(9,6) AS longitude, NULL::numeric(6,1) AS altitude,'
             ELSE '' END,             /* %10$s */
        v_gives,                      /* %11$s */
        v_prefix || '_country_id',    /* %12$I */
        v_stored                      /* %13$s */
    );

    RAISE DEBUG '[Job %] process_location: Creating temp source view %s with SQL: %', p_job_id, v_source_view_name, v_sql;
    EXECUTE v_sql;

    v_sql := format('SELECT count(*) FROM %I', v_source_view_name);
    RAISE DEBUG '[Job %] process_location: Counting relevant rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_relevant_rows_count;
    -- Rows whose listed columns give this location nothing may still clear it (second pass below).
    IF v_relevant_rows_count = 0 AND NOT EXISTS (
        SELECT 1 FROM jsonb_each(v_columns) AS c WHERE c.key <> 'country_id' AND (c.value->>1) = ANY (v_clear_raw)) THEN
        RAISE DEBUG '[Job %] process_location: No usable location data in this batch for step %. Skipping.', p_job_id, p_step_code;
        RETURN;
    END IF;

    RAISE DEBUG '[Job %] process_location: Calling sql_saga.temporal_merge for % rows (step: %).', p_job_id, v_relevant_rows_count, p_step_code;

    BEGIN
        -- Determine merge mode from job strategy, as for units (import.process_legal_unit): always a
        -- PATCH mode, so a NULL in the source keeps the stored value; clearing blanks is the job's
        -- choice (public.import_job.empty_cells), done in the second pass below.
        v_merge_mode := CASE v_definition.strategy
            WHEN 'replace_only' THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN 'update_only' THEN 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- dbmsxy: the strategy gates the unit (import.analyse_external_idents skips a row whose unit does not exist); a location is a piece of an existing unit, inserted or updated
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- insert_or_replace, insert_or_update, insert_only
        END;
        RAISE DEBUG '[Job %] process_location: Determined merge mode % from strategy %', p_job_id, v_merge_mode, v_definition.strategy;

        IF v_relevant_rows_count > 0 THEN
        CALL sql_saga.temporal_merge(
            target_table => 'public.location'::regclass,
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
        END IF;

        -- Second pass: where a row has a blank cell in a column the job chose to clear
        -- (import.empty_cell_clear_columns) and the unit has this location, set the stored value to
        -- NULL for the row's period, over only those columns (as import.clear_empty_cells does for
        -- units). It reads the data table, so a row that only clears takes no part in the merge
        -- above. The country is required and never cleared.
        -- A region cleared takes its region version with it (location_region_version_consistency:
        -- a location has both or neither).
        SELECT string_agg(format('CASE WHEN dt.%1$I IS NULL THEN NULL ELSE dt.%2$I END AS %3$I', c.value->>1, c.value->>0, c.key)
                          || CASE WHEN c.key = 'region_id'
                                  THEN format(', CASE WHEN dt.%1$I IS NULL THEN NULL ELSE (SELECT r.version_id FROM public.region AS r WHERE r.id = dt.%2$I) END AS region_version_id',
                                              c.value->>1, c.value->>0)
                                  ELSE '' END, ', ' ORDER BY c.key),
               string_agg(format('dt.%I IS NULL', c.value->>1), ' OR ' ORDER BY c.key)
          INTO v_clear_select, v_clear_blank
          FROM jsonb_each(v_columns) AS c
         WHERE c.key <> 'country_id' AND (c.value->>1) = ANY (v_clear_raw);
        IF v_clear_select IS NOT NULL THEN
            IF to_regclass('pg_temp.temp_loc_clear_source') IS NOT NULL THEN DROP TABLE temp_loc_clear_source; END IF;
            EXECUTE format($$
                CREATE TEMP TABLE temp_loc_clear_source ON COMMIT DROP AS
                SELECT dt.row_id, %5$s AS id, dt.valid_from, dt.valid_to, dt.valid_until, %2$s,
                       dt.edit_by_user_id, dt.edit_at, dt.edit_comment
                  FROM public.%1$I AS dt
                 WHERE dt.batch_seq = %6$L AND dt.action = 'use' AND NOT dt.errors ? %3$L
                   AND (%4$s) AND %5$s IS NOT NULL;
            $$, v_data_table_name /* %1$I */, v_clear_select /* %2$s */, p_step_code /* %3$L */,
                v_clear_blank /* %4$s */, v_stored /* %5$s */, p_batch_seq /* %6$L */);
            IF EXISTS (SELECT 1 FROM temp_loc_clear_source) THEN
                CALL sql_saga.temporal_merge(
                    target_table => 'public.location'::regclass,
                    source_table => 'temp_loc_clear_source'::regclass,
                    primary_identity_columns => ARRAY['id'],
                    mode => 'UPDATE_FOR_PORTION_OF',
                    row_id_column => 'row_id'
                );
                EXECUTE format($$
                    UPDATE public.%1$I AS dt
                       SET errors = dt.errors || jsonb_build_object(%2$L, f.error_message),
                           state = 'error'::public.import_data_state
                      FROM pg_temp.temporal_merge_feedback AS f
                     WHERE f.status = 'ERROR' AND dt.row_id = f.source_row_id;
                $$, v_data_table_name /* %1$I */, p_step_code /* %2$L */);
            END IF;
        END IF;

        v_sql := format($$ SELECT count(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.errors->%2$L IS NOT NULL $$,
            v_data_table_name, /* %1$I */
            p_step_code        /* %2$L */
        );
        RAISE DEBUG '[Job %] process_location: Counting merge errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;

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
        RAISE DEBUG '[Job %] process_location: Updating state post-merge with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        v_update_count := v_update_count - v_error_count;

        RAISE DEBUG '[Job %] process_location: Merge finished for step %. Success: %, Errors: %', p_job_id, p_step_code, v_update_count, v_error_count;

    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
        RAISE WARNING '[Job %] process_location: Error during temporal_merge for step %: %. SQLSTATE: %', p_job_id, p_step_code, error_message, SQLSTATE;
        v_sql := format($$UPDATE public.%1$I dt SET state = 'error'::public.import_data_state, errors = errors || jsonb_build_object('batch_error_process_location', %2$L) WHERE dt.batch_seq = $1$$,
                        v_data_table_name, /* %1$I */
                        error_message      /* %2$L */
        );
        RAISE DEBUG '[Job %] process_location: Marking rows as error in exception handler with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        RAISE; -- Re-throw
    END;

    RAISE DEBUG '[Job %] process_location (Batch): Finished for step %. Total Processed: %, Errors: %',
        p_job_id, p_step_code, v_update_count + v_error_count, v_error_count;
END;
$procedure$
;

END;
