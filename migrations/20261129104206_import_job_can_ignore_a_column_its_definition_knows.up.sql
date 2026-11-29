-- Migration 20261129104206: an import job can ignore a column of its file that the definition knows (dbmsxy).
-- The person importing sets a column to "ignore" on the upload page: the import then neither writes
-- nor clears it, as if the file did not have it. Owner 2026-11-29.
BEGIN;

ALTER TABLE public.import_job
    ADD COLUMN ignored_columns text[],
    ADD CONSTRAINT import_job_ignored_columns_are_upload_columns CHECK (
        ignored_columns IS NULL OR upload_columns IS NULL OR ignored_columns <@ upload_columns
    );
COMMENT ON COLUMN public.import_job.ignored_columns IS
'The upload columns the person importing chose to ignore: the import neither writes nor clears them, as if the file did not have them (admin.import_job_prepare copies no value, import.listed_raw_columns and import.empty_cell_clear_columns leave them out). A column the definition does not know is never imported, listed here or not. A subset of upload_columns; coordinates (latitude, longitude, altitude) are ignored together (admin.import_job_check_clear_columns). NULL: none ignored.';

CREATE OR REPLACE FUNCTION import.listed_raw_columns(job import_job)
 RETURNS text[]
 LANGUAGE sql
 STABLE
AS $function$
    SELECT COALESCE(array_agg(DISTINCT item.target_data_column->>'column_name'), ARRAY[]::text[])
    FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
         AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
    WHERE item.target_data_column->>'purpose' = 'source_input'
      AND (item.mapping->>'source_value' IS NOT NULL
           OR item.mapping->>'source_expression' IS NOT NULL
           OR ((item.source_column->>'column_name') = ANY (job.upload_columns)
               AND (item.source_column->>'column_name') <> ALL (COALESCE(job.ignored_columns, ARRAY[]::text[]))));
$function$
;

CREATE OR REPLACE FUNCTION import.empty_cell_clear_columns(job import_job)
 RETURNS text[]
 LANGUAGE sql
 STABLE
AS $function$
    SELECT CASE job.empty_cells
        WHEN 'keep' THEN ARRAY[]::text[]
        WHEN 'clear' THEN (
            SELECT COALESCE(array_agg(DISTINCT item.target_data_column->>'column_name'), ARRAY[]::text[])
            FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
                 AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
            WHERE item.target_data_column->>'purpose' = 'source_input'
              AND (item.source_column->>'column_name') = ANY (job.upload_columns)
              AND (item.source_column->>'column_name') <> ALL (COALESCE(job.ignored_columns, ARRAY[]::text[])))
        WHEN 'per_column' THEN (
            SELECT COALESCE(array_agg(DISTINCT item.target_data_column->>'column_name'), ARRAY[]::text[])
            FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
                 AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
            WHERE item.target_data_column->>'purpose' = 'source_input'
              AND (item.source_column->>'column_name') = ANY (job.empty_cells_clear_columns)
              AND (item.source_column->>'column_name') = ANY (job.upload_columns)
              AND (item.source_column->>'column_name') <> ALL (COALESCE(job.ignored_columns, ARRAY[]::text[])))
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

            select_expressions_list := array_append(select_expressions_list,
                -- A column the job ignores (import_job.ignored_columns) reaches no import step, as if
                -- the file did not have it; import.listed_raw_columns leaves it out too.
                CASE WHEN current_source_column->>'column_name' = ANY (COALESCE(job.ignored_columns, ARRAY[]::text[]))
                     THEN 'NULL' ELSE null_case_expr END);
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

    insert_stmt := format($$INSERT INTO public.%I (%s) SELECT %s FROM public.%I$$,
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
        empty_cells,
        empty_cells_clear_columns,
        ignored_columns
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
        v_source_job.empty_cells,
        v_source_job.empty_cells_clear_columns,
        v_source_job.ignored_columns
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
        WHERE c.table_schema = 'public' AND c.table_name = v_source_job.upload_table_name;
        PERFORM admin.import_job_keep_ignored_columns(v_new_job.id, v_source_columns);
        -- The clone states the source's file columns before its rows (import_job.upload_columns), so it
        -- writes what the source wrote. A source from before jobs stated them carried its whole upload table.
        UPDATE public.import_job
           SET upload_columns = COALESCE(v_source_job.upload_columns, v_source_columns)
         WHERE id = v_new_job.id;
        SELECT string_agg(format('%I', col), ', ') INTO v_column_list FROM unnest(v_source_columns) AS col;
        EXECUTE format('INSERT INTO public.%I (%s) SELECT %s FROM public.%I',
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

CREATE OR REPLACE FUNCTION admin.import_job_check_clear_columns()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_refused text[];
    v_incomplete text[];
BEGIN
    -- Coordinates are ignored together, as they are cleared together (import.clearable_raw_columns):
    -- a location has both latitude and longitude or neither.
    IF NEW.ignored_columns IS NOT NULL THEN
        WITH mapped AS (
            SELECT item.source_column->>'column_name' AS source_column, c.clear_group
              FROM jsonb_to_recordset(COALESCE(NEW.definition_snapshot->'import_mapping_list', '[]'::jsonb))
                   AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
              JOIN import.clearable_raw_columns() AS c ON c.raw_column = item.target_data_column->>'column_name'
             WHERE item.target_data_column->>'purpose' = 'source_input'
               AND item.source_column->>'column_name' = ANY (NEW.upload_columns)
               AND c.clear_group = 'coordinates')
        SELECT array_agg(m.source_column ORDER BY m.source_column) INTO v_incomplete
          FROM mapped AS m
         WHERE EXISTS (SELECT 1 FROM mapped AS t WHERE t.source_column = ANY (NEW.ignored_columns))
           AND m.source_column <> ALL (NEW.ignored_columns);
        IF v_incomplete IS NOT NULL THEN
            RAISE EXCEPTION 'Ignore % as well: coordinates are imported or ignored together.', array_to_string(v_incomplete, ', ')
                USING ERRCODE = 'check_violation';
        END IF;
    END IF;

    -- A list with another empty_cells, or outside upload_columns, is refused by the table's own
    -- checks (import_job_empty_cells_clear_columns_with_per_column, ..._are_upload_columns), which
    -- run after this trigger; this checks the per_column choice only.
    IF NEW.empty_cells IS DISTINCT FROM 'per_column' OR NEW.empty_cells_clear_columns IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT array_agg(c ORDER BY c) INTO v_refused
      FROM unnest(NEW.empty_cells_clear_columns) AS c
     WHERE c <> ALL (public.clearable_columns(NEW));
    IF v_refused IS NOT NULL THEN
        RAISE EXCEPTION 'These columns cannot be cleared: %. A unit always keeps its name, status, identifiers and links, and a location its country.', array_to_string(v_refused, ', ')
            USING ERRCODE = 'check_violation';
    END IF;

    -- The job's other source columns in a group a ticked column belongs to.
    WITH mapped AS (
        SELECT item.source_column->>'column_name' AS source_column, c.clear_group
          FROM jsonb_to_recordset(COALESCE(NEW.definition_snapshot->'import_mapping_list', '[]'::jsonb))
               AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
          JOIN import.clearable_raw_columns() AS c ON c.raw_column = item.target_data_column->>'column_name'
         WHERE item.target_data_column->>'purpose' = 'source_input'
           AND item.source_column->>'column_name' = ANY (NEW.upload_columns))
    SELECT array_agg(m.source_column ORDER BY m.source_column) INTO v_incomplete
      FROM mapped AS m
     WHERE m.clear_group IN (SELECT t.clear_group FROM mapped AS t WHERE t.source_column = ANY (NEW.empty_cells_clear_columns))
       AND m.source_column <> ALL (NEW.empty_cells_clear_columns);
    IF v_incomplete IS NOT NULL THEN
        RAISE EXCEPTION 'Tick % as well: coordinates are cleared together.', array_to_string(v_incomplete, ', ')
            USING ERRCODE = 'check_violation';
    END IF;

    RETURN NEW;
END;
$function$
;

-- The check also runs when ignored_columns changes.
DROP TRIGGER import_job_validate_clear_columns ON public.import_job;
CREATE TRIGGER import_job_validate_clear_columns
    BEFORE INSERT OR UPDATE OF empty_cells, empty_cells_clear_columns, upload_columns, ignored_columns ON public.import_job
    FOR EACH ROW EXECUTE FUNCTION admin.import_job_check_clear_columns();
COMMENT ON TRIGGER import_job_validate_clear_columns ON public.import_job IS
'Runs admin.import_job_check_clear_columns. Its name sorts after import_job_derive_trigger, so on INSERT the check reads the definition snapshot that trigger sets (BEFORE triggers fire in name order).';

END;
