```sql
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
    -- dbmsxy: the *_raw columns the job gives values for (import.listed_raw_columns), and per payload
    -- column of this location type the raw column that fills it.
    v_listed text[];
    v_prefix text;
    v_columns jsonb;
    v_payload text;
    -- What a row asks of the unit's stored location (import.location_row_sql).
    v_rule jsonb;
    -- Per row of the batch, whether it is merged or removes the location; one table per step, as the
    -- step's source view reads it.
    v_rows_table_name text;
    v_any_removes boolean;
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
    ELSIF v_job_mode = 'generic_unit' THEN
        -- The row's identifiers found its legal unit or its establishment (import.analyse_external_idents),
        -- as for statistical variables (import.process_statistical_variables).
        v_select_lu_id_expr := 'dt.legal_unit_id';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSE
        RAISE EXCEPTION '[Job %] process_location: Unhandled job mode % for unit ID selection.', p_job_id, v_job_mode;
    END IF;

    -- dbmsxy 1b: one merge per batch in the job's answer to empty cells, as for units
    -- (import.process_legal_unit). The source carries only the columns the file gives, so a column it
    -- does not give is untouched in both modes, a country included: a file without a country column
    -- never changes a stored country, and a new stretch takes the domestic country, from its region
    -- (admin.location_country_from_region) or else the location.country_id default (tgy816). The rows
    -- that take part, and those that remove the location, are what import.location_row_sql says, the
    -- definition analysis refused rows by.
    IF p_step_code NOT IN ('physical_location', 'postal_location') THEN
        RAISE EXCEPTION '[Job %] process_location: Invalid step_code %.', p_job_id, p_step_code;
    END IF;
    v_source_view_name := 'temp_loc_source_view_' || p_step_code;
    v_rows_table_name := 'temp_loc_rows_' || p_step_code;
    v_prefix := CASE p_step_code WHEN 'physical_location' THEN 'physical' ELSE 'postal' END;
    v_listed := import.listed_raw_columns(v_job);
    v_rule := import.location_row_sql(v_job, p_step_code, 'dt');
    -- Each payload column of the location: the data-table column with its analysed value, and the
    -- raw data-table column that fills it.
    v_columns := jsonb_build_object(
        'address_part1', jsonb_build_array(v_prefix || '_address_part1', v_prefix || '_address_part1_raw'),
        'address_part2', jsonb_build_array(v_prefix || '_address_part2', v_prefix || '_address_part2_raw'),
        'address_part3', jsonb_build_array(v_prefix || '_address_part3', v_prefix || '_address_part3_raw'),
        'postcode', jsonb_build_array(v_prefix || '_postcode', v_prefix || '_postcode_raw'),
        'postplace', jsonb_build_array(v_prefix || '_postplace', v_prefix || '_postplace_raw'),
        'region_id', jsonb_build_array(v_prefix || '_region_id', v_prefix || '_region_code_raw'),
        'country_id', jsonb_build_array(v_prefix || '_country_id', v_prefix || '_country_iso_2_raw'),
        'data_source_id', jsonb_build_array('data_source_id', 'data_source_code_raw'))
        || CASE WHEN p_step_code = 'physical_location' THEN jsonb_build_object(
        'latitude', jsonb_build_array('latitude', 'latitude_raw'),
        'longitude', jsonb_build_array('longitude', 'longitude_raw'),
        'altitude', jsonb_build_array('altitude', 'altitude_raw')) ELSE '{}'::jsonb END;
    -- The file's columns, with the region's version beside its region (location_region_version_consistency:
    -- a location has both or neither).
    SELECT string_agg(format('dt.%I AS %I', c.value->>0, c.key)
                      || CASE WHEN c.key = 'region_id'
                              THEN format(', (SELECT r.version_id FROM public.region AS r WHERE r.id = dt.%I) AS region_version_id', c.value->>0)
                              ELSE '' END, ', ' ORDER BY c.key)
      INTO v_payload
      FROM jsonb_each(v_columns) AS c
     WHERE (c.value->>1) = ANY (v_listed);
    IF v_payload IS NULL OR v_rule->>'stored' IS NULL THEN
        RAISE DEBUG '[Job %] process_location: The file has no column of step %. Skipping.', p_job_id, p_step_code;
        RETURN;
    END IF;

    -- Per row of the batch: whether it is merged or removes the location. A source view left by an earlier
    -- job in this transaction goes first: its columns are that job's file, which a replace cannot drop.
    IF to_regclass('pg_temp.' || quote_ident(v_source_view_name)) IS NOT NULL THEN
        EXECUTE format('DROP VIEW pg_temp.%I', v_source_view_name);
    END IF;
    IF to_regclass('pg_temp.' || quote_ident(v_rows_table_name)) IS NOT NULL THEN
        EXECUTE format('DROP TABLE pg_temp.%I', v_rows_table_name);
    END IF;
    EXECUTE format($$
        CREATE TEMP TABLE %6$I ON COMMIT DROP AS
        SELECT dt.row_id, s.id AS stored_id, dt.valid_from, dt.valid_until,
               dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
               (%3$s) AS takes_part, (%4$s) AS removes
          FROM public.%1$I AS dt
          CROSS JOIN LATERAL %5$s AS s
         WHERE dt.batch_seq = %2$L AND dt.action = 'use';
    $$, v_data_table_name /* %1$I */, p_batch_seq /* %2$L */, v_rule->>'takes_part' /* %3$s */,
        v_rule->>'removes' /* %4$s */, v_rule->>'stored' /* %5$s */, v_rows_table_name /* %6$I */);

    -- An updatable view over the data table, so the merge writes its identity and feedback back. It
    -- reads the same rule as the rows table, not the table itself, so each stays free to be dropped.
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
            dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
            dt.errors, dt.merge_status
        FROM public.%4$I dt
        WHERE dt.batch_seq = %5$L
          AND dt.action = 'use'
          AND EXISTS (SELECT 1 FROM %9$s AS s WHERE %10$s);
    $$,
        v_source_view_name,           /* %1$I */
        v_select_lu_id_expr,          /* %2$s */
        v_select_est_id_expr,         /* %3$s */
        v_data_table_name,            /* %4$I */
        p_batch_seq,                  /* %5$L */
        v_prefix || '_location_id',   /* %6$I */
        v_prefix,                     /* %7$L */
        v_payload,                    /* %8$s */
        v_rule->>'stored',            /* %9$s */
        v_rule->>'takes_part'         /* %10$s */
    );

    RAISE DEBUG '[Job %] process_location: Creating temp source view %s with SQL: %', p_job_id, v_source_view_name, v_sql;
    EXECUTE v_sql;

    v_sql := format('SELECT count(*) FROM %I', v_source_view_name);
    RAISE DEBUG '[Job %] process_location: Counting relevant rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_relevant_rows_count;
    -- Rows outside the merge may still remove the location (below).
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM pg_temp.%I WHERE removes)', v_rows_table_name) INTO v_any_removes;
    IF v_relevant_rows_count = 0 AND NOT v_any_removes THEN
        RAISE DEBUG '[Job %] process_location: No usable location data in this batch for step %. Skipping.', p_job_id, p_step_code;
        RETURN;
    END IF;

    RAISE DEBUG '[Job %] process_location: Calling sql_saga.temporal_merge for % rows (step: %).', p_job_id, v_relevant_rows_count, p_step_code;

    BEGIN
        -- The job's answer to empty cells (public.import_job.empty_cells): patch ("Empty keeps") keeps
        -- what an empty cell leaves NULL, upsert ("Empty clears") clears it. Every strategy merges the
        -- entity: the strategy gates the unit (import.analyse_external_idents skips a row whose unit
        -- does not exist), and a location is a piece of an existing unit, inserted or updated.
        v_merge_mode := CASE v_job.empty_cells
            WHEN 'upsert' THEN 'MERGE_ENTITY_UPSERT'::sql_saga.temporal_merge_mode
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode
        END;
        RAISE DEBUG '[Job %] process_location: Merge mode % from empty cells %', p_job_id, v_merge_mode, v_job.empty_cells;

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

        -- A row that leaves every column of the stored location empty under Empty clears removes the
        -- location for the row's period: a location of no values is no location (owner 2026-12-01
        -- 10:11, 2026-12-02 09:34).
        IF v_any_removes THEN
            IF to_regclass('pg_temp.temp_loc_remove_source') IS NOT NULL THEN DROP TABLE temp_loc_remove_source; END IF;
            EXECUTE format($$
                CREATE TEMP TABLE temp_loc_remove_source ON COMMIT DROP AS
                SELECT r.row_id, r.stored_id AS id, r.valid_from, r.valid_until, r.edit_by_user_id, r.edit_at, r.edit_comment
                  FROM pg_temp.%I AS r WHERE r.removes;
            $$, v_rows_table_name);
            CALL sql_saga.temporal_merge(
                target_table => 'public.location'::regclass,
                source_table => 'temp_loc_remove_source'::regclass,
                primary_identity_columns => ARRAY['id'],
                mode => 'DELETE_FOR_PORTION_OF',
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
```
