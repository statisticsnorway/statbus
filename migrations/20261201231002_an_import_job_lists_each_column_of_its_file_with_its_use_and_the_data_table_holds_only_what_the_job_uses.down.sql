-- Down Migration 20261201231002: a job's file columns go back to import_job.upload_columns (a plain list),
-- and an unused column is kept again as a purpose 'ignored' <name>_raw data column.
BEGIN;

ALTER TABLE public.import_job ADD COLUMN upload_columns text[];
UPDATE public.import_job AS j
   SET upload_columns = (SELECT array_agg(jc.column_name ORDER BY jc.ordinal)
                           FROM public.import_job_column AS jc WHERE jc.job_id = j.id)
 WHERE EXISTS (SELECT 1 FROM public.import_job_column AS jc WHERE jc.job_id = j.id);

CREATE OR REPLACE FUNCTION admin.import_job_keep_ignored_columns(p_job_id integer, p_column_names text[])
 RETURNS text[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'admin', 'pg_temp'
AS $function$
DECLARE
    v_job public.import_job;
    v_added text[] := ARRAY[]::text[];
    v_col text;
    v_role text;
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

    FOR v_col IN
        SELECT DISTINCT trim(c) FROM unnest(p_column_names) AS c
        WHERE trim(c) <> ''
          AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_job.definition_snapshot->'import_source_column_list') AS sc
                          WHERE sc->>'column_name' = trim(c))
          AND NOT EXISTS (SELECT 1 FROM information_schema.columns
                          WHERE table_schema = 'public' AND table_name = v_job.upload_table_name AND column_name = trim(c))
        ORDER BY 1
    LOOP
        EXECUTE format('ALTER TABLE public.%I ADD COLUMN %I TEXT', v_job.upload_table_name, v_col);
        -- 4ecmkz: the data table may already have <name>_raw, filled by the job itself: a job dated by
        -- its time frame fills valid_from_raw and valid_to_raw. The file's column is then kept in the
        -- upload table only; the job's own data column stays as the definition fills it.
        IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                        WHERE table_schema = 'public' AND table_name = v_job.data_table_name
                          AND column_name = v_col || '_raw') THEN
            EXECUTE format('ALTER TABLE public.%I ADD COLUMN %I TEXT', v_job.data_table_name, v_col || '_raw');
            UPDATE public.import_job
               SET definition_snapshot = jsonb_set(
                       definition_snapshot, '{import_data_column_list}',
                       (definition_snapshot->'import_data_column_list') || jsonb_build_array(jsonb_build_object(
                           'id', NULL, 'step_id', NULL, 'priority', NULL,
                           'column_name', v_col || '_raw', 'column_type', 'TEXT',
                           'purpose', 'ignored', 'is_nullable', true, 'default_value', NULL,
                           'is_uniquely_identifying', false, 'target_pg_type', NULL,
                           'created_at', NULL, 'updated_at', NULL)))
             WHERE id = p_job_id
            RETURNING * INTO v_job;
        END IF;
        v_added := v_added || v_col;
    END LOOP;

    IF cardinality(v_added) > 0 THEN
        NOTIFY pgrst, 'reload schema';
    END IF;
    RETURN v_added;
END;
$function$
;

CREATE OR REPLACE FUNCTION admin.import_job_check_file_requires()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_inserting boolean;
    v_missing text[];
BEGIN
    IF NEW.upload_columns IS NULL THEN
        RETURN NEW;
    END IF;
    v_inserting := (NEW.definition_snapshot->'import_definition'->>'strategy') IN ('insert_only', 'insert_or_update', 'insert_or_replace');

    -- Per step of the definition with a requirement that applies: the source columns that meet it.
    -- A step is missing when the header has none of them.
    WITH required AS (
        SELECT (item.target_data_column->>'step_id')::integer AS step_id,
               item.target_data_column->>'file_requires' AS file_requires,
               item.source_column->>'column_name' AS source_column,
               (item.source_column->>'priority')::integer AS source_priority
          FROM jsonb_to_recordset(COALESCE(NEW.definition_snapshot->'import_mapping_list', '[]'::jsonb))
               AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
         WHERE item.source_column IS NOT NULL
           AND item.target_data_column->>'purpose' = 'source_input'
           AND (item.target_data_column->>'file_requires' = 'one_of_step'
                OR (v_inserting AND item.target_data_column->>'file_requires' = 'one_of_step_when_inserting'))
    ), missing AS (
        SELECT r.step_id, r.file_requires, array_agg(r.source_column ORDER BY r.source_priority) AS columns
          FROM required AS r
         GROUP BY r.step_id, r.file_requires
        HAVING NOT bool_or(r.source_column = ANY (NEW.upload_columns))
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
                NEW.definition_snapshot->'import_definition'->>'name', array_to_string(v_missing, '; ')
            USING ERRCODE = 'check_violation',
                  HINT = CASE WHEN v_inserting
                              THEN 'Add the columns to the file, or, to change only units that exist, import it with a definition that only updates (strategy update_only).'
                              ELSE 'Add the columns to the file.' END;
    END IF;
    RETURN NEW;
END;
$function$
;

CREATE TRIGGER import_job_validate_file_requires
    BEFORE INSERT OR UPDATE OF upload_columns ON public.import_job
    FOR EACH ROW EXECUTE FUNCTION admin.import_job_check_file_requires();
GRANT EXECUTE ON FUNCTION admin.import_job_keep_ignored_columns(integer, text[]) TO authenticated;

DROP FUNCTION public.import_job_preview_columns(integer, text[]);
DROP FUNCTION public.import_job_accept_upload_columns(integer, text[]);
CREATE OR REPLACE FUNCTION public.import_job_accept_upload_columns(p_job_id integer, p_column_names text[])
 RETURNS text[]
 LANGUAGE sql
AS $function$
    SELECT admin.import_job_keep_ignored_columns(p_job_id, p_column_names);
$function$
;
GRANT EXECUTE ON FUNCTION public.import_job_accept_upload_columns(integer, text[]) TO authenticated;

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
           OR (item.source_column->>'column_name') = ANY (job.upload_columns));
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
            SELECT COALESCE(array_agg(DISTINCT item.target_data_column->>'column_name'), ARRAY[]::text[])
            FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
                 AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
            WHERE item.target_data_column->>'purpose' = 'source_input'
              AND (item.source_column->>'column_name') = ANY (job.upload_columns))
    END;
$function$
;

CREATE OR REPLACE FUNCTION admin.check_import_job_state_for_insert()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    job_state public.import_job_state;
    job_slug text;
    job_id integer;
    job_upload_columns text[];
    unknown_columns text[];
BEGIN
    -- Extract job_slug from trigger name (format: tablename_check_state_before_insert)
    -- Using job_slug instead of job_id ensures trigger names are stable across test runs
    -- since slugs are deterministic while job_ids may vary between test runs
    job_slug := TG_ARGV[0]::text;

    SELECT id, state, upload_columns INTO job_id, job_state, job_upload_columns
    FROM public.import_job
    WHERE slug = job_slug;

    IF job_state != 'waiting_for_upload' THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) is not in waiting_for_upload state', job_id, job_slug;
    END IF;

    -- The file's columns are stated before its rows (public.import_job.upload_columns).
    IF job_upload_columns IS NULL THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) has not stated the columns its file carries', job_id, job_slug
            USING HINT = format('State them before the rows: UPDATE public.import_job SET upload_columns = ARRAY[''tax_ident'', ''name''] WHERE slug = %L; (the header of the file, each a column of public.%I)', job_slug, TG_TABLE_NAME);
    END IF;

    SELECT array_agg(c ORDER BY c) INTO unknown_columns
    FROM unnest(job_upload_columns) AS c
    WHERE NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_attribute AS a
        WHERE a.attrelid = TG_RELID AND a.attname = c AND a.attnum > 0 AND NOT a.attisdropped);
    IF unknown_columns IS NOT NULL THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) lists upload columns that public.% does not have: %', job_id, job_slug, TG_TABLE_NAME, array_to_string(unknown_columns, ', ');
    END IF;

    RETURN NULL; -- For BEFORE triggers with FOR EACH STATEMENT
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

    -- dbmsxy: the source view writes only what the job's file gives (public.import_job.upload_columns),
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
    -- for the merge's feedback.
    v_stored := format('(SELECT l.id FROM public.location AS l WHERE l.type = %1$L::public.location_type'
                       ' AND l.legal_unit_id IS NOT DISTINCT FROM %2$s AND l.establishment_id IS NOT DISTINCT FROM %3$s LIMIT 1)',
                       v_prefix, v_select_lu_id_expr, v_select_est_id_expr);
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
            WHEN 'update_only' THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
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
        SELECT string_agg(format('CASE WHEN dt.%1$I IS NULL THEN NULL ELSE dt.%2$I END AS %3$I', c.value->>1, c.value->>0, c.key), ', ' ORDER BY c.key),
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

COMMENT ON FUNCTION admin.import_job_keep_ignored_columns(integer,text[]) IS 'Keeps uploaded columns that the job''s definition does not map (STATBUS-545), for example a statistical variable disabled after the file was downloaded. For each name in p_column_names that is neither a source column of the job''s definition_snapshot nor already in the upload table: adds it to the upload table, and, unless the data table already has <name>_raw (a column the job fills itself, such as valid_from_raw of a job dated by its time frame, 4ecmkz), adds <name>_raw to the data table (TEXT) and appends {column_name: <name>_raw, purpose: ignored, step_id: null} to definition_snapshot.import_data_column_list. No import step reads an ignored column: the steps select data columns by purpose or step_id. admin.import_job_prepare copies the values and warns about them. Callers: public.import_job_clone, public.import_job_accept_upload_columns (the upload route, before COPY). Returns the names added to the upload table.';
COMMENT ON FUNCTION import_job_accept_upload_columns(integer,text[]) IS 'Called by the upload route with the file''s header names before it COPYs into the upload table, so a file with columns the job''s definition no longer maps loads instead of failing. See admin.import_job_keep_ignored_columns. Returns the names that were added as ignored columns.';
COMMENT ON FUNCTION import.listed_raw_columns(import_job) IS 'The *_raw data-table columns a job gives values for: mapped from a column in import_job.upload_columns, or given by the definition or job itself (a fixed value, a job default). Processing writes only values these columns give.';
COMMENT ON FUNCTION import.empty_cell_clear_columns(import_job) IS 'The *_raw data-table columns whose empty cell clears the stored value of an existing unit, per import_job.empty_cells: none for patch, every column the file carries for upsert.';
COMMENT ON FUNCTION admin.import_job_check_file_requires() IS 'Refuses a header (import_job.upload_columns) without what the definition''s strategy requires of a file, per step (import_data_column.file_requires, read from the definition snapshot): it names the missing columns and the way out. Runs before any row is read, so an upload fails at once rather than row by row.';
COMMENT ON COLUMN public.import_job.upload_columns IS 'The columns of the upload table the file carries, stated before its rows arrive (the browser sets it from the header row; a script sets it with UPDATE public.import_job SET upload_columns = ARRAY[...] WHERE slug = ...). NULL means not stated yet, and the upload table refuses rows (admin.check_import_job_state_for_insert). Processing writes only values the listed columns give: a column the file does not carry keeps the stored value (import.patch_source_column).';

DROP FUNCTION admin.import_job_state_file_columns(integer, text[]);
DROP FUNCTION import.file_column_uses(public.import_job, text[]);
DROP TABLE public.import_job_column;
DROP TYPE public.import_job_column_use;

END;
