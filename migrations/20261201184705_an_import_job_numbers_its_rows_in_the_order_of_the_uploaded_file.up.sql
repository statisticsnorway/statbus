BEGIN;

-- ahv2q2: an import job numbers its rows in the order of the uploaded file. The upload table gets
-- row_id, given to each line as COPY reads it; prepare copies it into the data table's row_id.
-- COPY can store a later line in free space on an earlier page, so the upload table's physical
-- order, which prepare used to number by, is not the file's.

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
        WHEN 'analysed' THEN batch_seq IS NOT NULL AND action IS NOT NULL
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

CREATE OR REPLACE FUNCTION admin.import_job_prepare(job import_job)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
DECLARE
    insert_stmt TEXT;
    insert_columns_list TEXT[] := ARRAY[]::TEXT[];
    select_expressions_list TEXT[] := ARRAY[]::TEXT[];
    insert_columns TEXT;
    select_clause TEXT;
    item_rec RECORD;
    current_mapping JSONB;
    current_source_column JSONB;
    current_target_data_column JSONB;
    error_message TEXT;
    snapshot JSONB := job.definition_snapshot;
    null_values TEXT[];
    null_case_expr TEXT;
    ignored_columns TEXT[] := ARRAY[]::TEXT[];
BEGIN
    RAISE DEBUG '[Job %] Preparing data: Moving from % to %', job.id, job.upload_table_name, job.data_table_name;

    IF snapshot IS NULL OR snapshot->'import_mapping_list' IS NULL THEN
        RAISE EXCEPTION '[Job %] Invalid or missing import_mapping_list in definition_snapshot', job.id;
    END IF;

    FOR item_rec IN
        SELECT *
        FROM jsonb_to_recordset(COALESCE(snapshot->'import_mapping_list', '[]'::jsonb))
            AS item(mapping JSONB, source_column JSONB, target_data_column JSONB)
        ORDER BY (item.mapping->>'id')::integer
    LOOP
        current_mapping := item_rec.mapping;
        current_source_column := item_rec.source_column;
        current_target_data_column := item_rec.target_data_column;

        IF current_target_data_column IS NULL OR current_target_data_column = 'null'::jsonb THEN
            RAISE EXCEPTION '[Job %] Mapping ID % refers to non-existent target_data_column.', job.id, current_mapping->>'id';
        END IF;

        IF current_target_data_column->>'purpose' != 'source_input' THEN
            RAISE DEBUG '[Job %] Skipping mapping ID % because target data column % (ID: %) is not for ''source_input''. Purpose: %',
                        job.id, current_mapping->>'id', current_target_data_column->>'column_name', current_target_data_column->>'id', current_target_data_column->>'purpose';
            CONTINUE;
        END IF;

        insert_columns_list := array_append(insert_columns_list, format('%I', current_target_data_column->>'column_name'));

        IF current_mapping->>'source_value' IS NOT NULL THEN
            select_expressions_list := array_append(select_expressions_list, format('%L', current_mapping->>'source_value'));
        ELSIF current_mapping->>'source_expression' IS NOT NULL THEN
            select_expressions_list := array_append(select_expressions_list,
                CASE current_mapping->>'source_expression'
                    WHEN 'now' THEN 'statement_timestamp()'
                    WHEN 'default' THEN
                        CASE current_target_data_column->>'column_name'
                            WHEN 'valid_from_raw' THEN format('%L', job.default_valid_from)
                            WHEN 'valid_to_raw' THEN format('%L', job.default_valid_to)
                            WHEN 'data_source_code_raw' THEN format('%L', job.default_data_source_code)
                            ELSE 'NULL'
                        END
                    ELSE 'NULL'
                END
            );
        ELSIF current_mapping->>'source_column_id' IS NOT NULL THEN
            IF current_source_column IS NULL OR current_source_column = 'null'::jsonb THEN
                 RAISE EXCEPTION '[Job %] Could not find source column details for source_column_id % in mapping ID %.', job.id, current_mapping->>'source_column_id', current_mapping->>'id';
            END IF;
            SELECT ARRAY(
                SELECT jsonb_array_elements_text(job.definition_snapshot->'import_definition'->'import_as_null')
            ) INTO null_values;

            -- Strip ' | ...' separator from uploaded values (e.g. '01.11 | Growing of cereals').
            -- The Excel download (app/src/lib/excel-reference-sheets.ts) creates reference sheets
            -- with "code | name" dropdowns so users see human-readable labels when editing.
            -- When users select from these dropdowns, the cell value becomes "code | name".
            -- SPLIT_PART extracts just the code before the separator for lookup joins.
            -- SPLIT_PART('01.11', ' | ', 1) returns '01.11' unchanged — harmless when no separator.
            -- Then check for null values.
            null_case_expr := format('CASE WHEN UPPER(TRIM(SPLIT_PART(%I, %L, 1))) IN (%s) THEN NULL ELSE TRIM(SPLIT_PART(%I, %L, 1)) END',
                current_source_column->>'column_name',
                ' | ',
                (SELECT string_agg(format('UPPER(%L)', trim(nv)), ', ') FROM unnest(null_values) AS nv),
                current_source_column->>'column_name',
                ' | '
            );

            select_expressions_list := array_append(select_expressions_list, null_case_expr);
        ELSE
            RAISE EXCEPTION '[Job %] Mapping ID % for target data column % (ID: %) has no valid source (column/value/expression). This should not happen.', job.id, current_mapping->>'id', current_target_data_column->>'column_name', current_target_data_column->>'id';
        END IF;
    END LOOP;

    IF array_length(insert_columns_list, 1) = 0 THEN
        RAISE DEBUG '[Job %] No mapped source_input columns found to insert. Skipping prepare.', job.id;
        RETURN;
    END IF;

    -- Ignored columns (purpose 'ignored', STATBUS-545): uploaded columns the
    -- definition does not map. Their values are copied as is to <column>_raw
    -- for display; no import step reads them.
    FOR item_rec IN
        SELECT dc->>'column_name' AS data_column, left(dc->>'column_name', -length('_raw')) AS upload_column
        FROM jsonb_array_elements(snapshot->'import_data_column_list') AS dc
        WHERE dc->>'purpose' = 'ignored'
        ORDER BY 1
    LOOP
        insert_columns_list := array_append(insert_columns_list, format('%I', item_rec.data_column));
        select_expressions_list := array_append(select_expressions_list, format('%I', item_rec.upload_column));
        ignored_columns := ignored_columns || item_rec.data_column;
    END LOOP;

    insert_columns := array_to_string(insert_columns_list, ', ');
    select_clause := array_to_string(select_expressions_list, ', ');

    -- Each data row keeps the number its line got at upload (the upload table's row_id), so row N
    -- is line N of the file in the review, the download and every message.
    insert_stmt := format($$INSERT INTO public.%I (row_id, %s) OVERRIDING SYSTEM VALUE SELECT row_id, %s FROM public.%I$$,
                            job.data_table_name, insert_columns, select_clause, job.upload_table_name);

    BEGIN
        RAISE DEBUG '[Job %] Executing prepare insert: %', job.id, insert_stmt;
        EXECUTE insert_stmt;

        DECLARE data_table_count INT;
        BEGIN
            EXECUTE format($$SELECT count(*) FROM public.%I$$, job.data_table_name) INTO data_table_count;
            RAISE DEBUG '[Job %] Rows in data table % after prepare: %', job.id, job.data_table_name, data_table_count;
        END;

        -- A warning on every row with a value in an ignored column, keyed by
        -- the data column like other row warnings, and one warning per ignored
        -- column on the job, keyed the same way. A column usually becomes
        -- ignored through the lifecycle: its statistical variable or
        -- identifier type was disabled after the file was made. The warning
        -- names that cause, so the user sees a lifecycle change, not a fault.
        DECLARE
            v_ignored text;
            v_column text;
            v_reason text;
            v_ident_code text;
            v_count bigint;
            v_column_warning jsonb := '{}'::jsonb;
        BEGIN
            FOREACH v_ignored IN ARRAY ignored_columns LOOP
                v_column := left(v_ignored, -length('_raw'));
                -- An identifier column is <code> or <prefix>_<code>, e.g.
                -- tax_ident and legal_unit_tax_ident for the type tax_ident.
                SELECT eit.code INTO v_ident_code
                FROM public.external_ident_type AS eit
                WHERE NOT eit.enabled
                  AND v_column ~ ('(^|_)' || eit.code || '$')
                ORDER BY length(eit.code) DESC
                LIMIT 1;
                v_reason := CASE
                    WHEN EXISTS (SELECT 1 FROM public.stat_definition AS sd
                                  WHERE sd.code = v_column AND NOT sd.enabled)
                        THEN format('Ignored: statistical variable %s is disabled', v_column)
                    WHEN v_ident_code IS NOT NULL
                        THEN format('Ignored: identifier type %s is disabled', v_ident_code)
                    ELSE 'Ignored: not in the import definition'
                END;
                EXECUTE format(
                    $$UPDATE public.%1$I SET warnings = COALESCE(warnings, '{}'::jsonb)
                          || jsonb_build_object(%2$L, %4$L)
                      WHERE NULLIF(trim(%3$I), '') IS NOT NULL$$,
                    job.data_table_name, v_ignored, v_ignored, v_reason);
                GET DIAGNOSTICS v_count = ROW_COUNT;
                v_column_warning := v_column_warning || jsonb_build_object(v_ignored,
                    format('%s (%s values)', v_reason, v_count));
            END LOOP;
            IF v_column_warning <> '{}'::jsonb THEN
                UPDATE public.import_job SET warning = v_column_warning WHERE id = job.id;
            END IF;
        END;
    EXCEPTION
        WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
            RAISE WARNING '[Job %] Error preparing data: %', job.id, error_message;
            UPDATE public.import_job SET error = jsonb_build_object('prepare_error', error_message)::TEXT, state = 'failed' WHERE id = job.id;
    END;

    EXECUTE format($$UPDATE public.%I SET state = %L, last_completed_priority = 0 WHERE state IS NULL OR state != %L$$,
                   job.data_table_name, 'pending', 'error');

END;
$function$
;

CREATE OR REPLACE FUNCTION public.import_job_clone(p_source_job_id integer, p_slug text DEFAULT NULL::text)
 RETURNS import_job
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_source_job public.import_job;
    v_new_job public.import_job;
    v_source_upload_table_exists BOOLEAN;
    v_source_columns text[];
    v_column_list text;
BEGIN
    -- 1. Get the source job record
    SELECT * INTO v_source_job FROM public.import_job WHERE id = p_source_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Source import job with ID % not found.', p_source_job_id;
    END IF;

    -- 2. Create a new job by inserting a copy of the old one's configuration.
    -- The BEFORE INSERT trigger `import_job_derive_trigger` will handle setting a new slug,
    -- table names, snapshot, user_id (to current user), expires_at, etc.
    INSERT INTO public.import_job (
        slug,
        description,
        note,
        time_frame_ident,
        default_valid_from,
        default_valid_to,
        default_data_source_code,
        analysis_batch_size,
        processing_batch_size,
        review,
        edit_comment,
        definition_id,
        empty_cells
    ) VALUES (
        p_slug,
        'Clone of job #' || v_source_job.id || ': ' || COALESCE(v_source_job.description, ''),
        v_source_job.note,
        v_source_job.time_frame_ident,
        CASE WHEN v_source_job.time_frame_ident IS NOT NULL THEN NULL ELSE v_source_job.default_valid_from END,
        CASE WHEN v_source_job.time_frame_ident IS NOT NULL THEN NULL ELSE v_source_job.default_valid_to END,
        v_source_job.default_data_source_code,
        v_source_job.analysis_batch_size,
        v_source_job.processing_batch_size,
        v_source_job.review,
        v_source_job.edit_comment,
        v_source_job.definition_id,
        v_source_job.empty_cells
    ) RETURNING * INTO v_new_job;

    -- 3. Check if the source upload table exists.
    SELECT to_regclass('public.' || v_source_job.upload_table_name) IS NOT NULL INTO v_source_upload_table_exists;

    -- 4. If it exists, copy data from old upload table to new upload table.
    -- The definition may have changed since the source job was created (for
    -- example a statistical variable disabled), so the source can have columns
    -- the new job does not map. They are kept as ignored columns
    -- (admin.import_job_keep_ignored_columns, STATBUS-545), then the rows are
    -- copied column by name.
    IF v_source_upload_table_exists THEN
        RAISE DEBUG '[Job Clone] Copying data from % to %', v_source_job.upload_table_name, v_new_job.upload_table_name;
        SELECT array_agg(c.column_name::text ORDER BY c.ordinal_position) INTO v_source_columns
        FROM information_schema.columns AS c
        WHERE c.table_schema = 'public' AND c.table_name = v_source_job.upload_table_name
          AND c.column_name <> 'row_id';  -- the upload's own line number, not a file column
        PERFORM admin.import_job_keep_ignored_columns(v_new_job.id, v_source_columns);
        -- The clone states the source's file columns before its rows (import_job.upload_columns), so it
        -- writes what the source wrote. A source from before jobs stated them carried its whole upload table.
        UPDATE public.import_job
           SET upload_columns = COALESCE(v_source_job.upload_columns, v_source_columns)
         WHERE id = v_new_job.id;
        SELECT string_agg(format('%I', col), ', ') INTO v_column_list FROM unnest(v_source_columns) AS col;
        -- In the source's line order, so the clone numbers its rows as the source did.
        EXECUTE format('INSERT INTO public.%I (%s) SELECT %s FROM public.%I ORDER BY row_id',
                       v_new_job.upload_table_name, v_column_list, v_column_list, v_source_job.upload_table_name);
        
        -- The AFTER INSERT trigger on the new upload table will automatically set the
        -- new job's state to 'upload_completed', which in turn will enqueue it for processing.
        RAISE DEBUG '[Job Clone] Data copy complete. Job % has been enqueued automatically.', v_new_job.id;
    ELSE
        RAISE DEBUG '[Job Clone] Source upload table % not found. New job % created in "waiting_for_upload" state.', v_source_job.upload_table_name, v_new_job.id;
    END IF;
    
    -- 5. Return the newly created job.
    RETURN v_new_job;
END;
$function$
;


-- Upload tables of existing jobs get row_id as their data rows are numbered today: prepare copied
-- them in physical order, so the k-th row by ctid became data row k. Their numbering is unchanged;
-- a clone of such a job copies them in that order.
DO $backfill$
DECLARE
    v_job record;
BEGIN
    FOR v_job IN
        SELECT j.id, j.upload_table_name
        FROM public.import_job AS j
        WHERE to_regclass(format('public.%I', j.upload_table_name)) IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM information_schema.columns AS c
                          WHERE c.table_schema = 'public' AND c.table_name = j.upload_table_name
                            AND c.column_name = 'row_id')
        ORDER BY j.id
    LOOP
        EXECUTE format('ALTER TABLE public.%I ADD COLUMN row_id integer', v_job.upload_table_name);
        EXECUTE format($$WITH numbered AS (SELECT ctid AS c, row_number() OVER (ORDER BY ctid) AS n FROM public.%1$I)
                         UPDATE public.%1$I AS u SET row_id = numbered.n FROM numbered WHERE u.ctid = numbered.c$$,
                       v_job.upload_table_name);
        EXECUTE format('ALTER TABLE public.%I ALTER COLUMN row_id SET NOT NULL, ALTER COLUMN row_id ADD GENERATED ALWAYS AS IDENTITY, ADD PRIMARY KEY (row_id)',
                       v_job.upload_table_name);
        EXECUTE format($$SELECT setval(pg_get_serial_sequence(%L, 'row_id'), GREATEST((SELECT max(row_id) FROM public.%I), 1))$$,
                       format('public.%I', v_job.upload_table_name), v_job.upload_table_name);
    END LOOP;
END;
$backfill$;

END;
