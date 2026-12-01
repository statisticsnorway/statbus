-- Migration 20261201231002: an import job lists each column of its file with its use, and the data table
-- holds only what the job uses (dbmsxy item 9, owner 2026-11-30 06:53-18:16).
--
-- The upload table is the file as it is. The data table is what the job uses, after analysis and
-- processing under the definition's rules. public.import_job_column records each column of the file
-- once, when the upload states its header, with what the job does with it and why. It replaces
-- import_job.upload_columns (the header as a plain list) and STATBUS-545's keeping of an unused column
-- as a purpose 'ignored' <name>_raw data column (admin.import_job_keep_ignored_columns), whose clash
-- with a column the job fills itself was 4ecmkz.
BEGIN;

CREATE TYPE public.import_job_column_use AS ENUM ('used', 'ignored', 'unknown', 'filled_by_job');
COMMENT ON TYPE public.import_job_column_use IS
'What an import job does with one column of its file (public.import_job_column.use). used: the definition reads it into a data column (import_job_column.data_column). ignored: the definition names the column and skips it on purpose (import_mapping.is_ignored). unknown: the definition does not know the column; import_job_column.reason names a known cause, such as a statistical variable or identifier type disabled after the file was made. filled_by_job: the job fills that value itself, e.g. valid_from and valid_to of a job dated by its time frame. Only a used column reaches the data table; the others stay in the upload table as uploaded.';

CREATE TABLE public.import_job_column (
    job_id integer NOT NULL REFERENCES public.import_job (id) ON DELETE CASCADE,
    ordinal integer NOT NULL CHECK (ordinal >= 1),
    column_name text NOT NULL CHECK (column_name <> ''),
    use public.import_job_column_use NOT NULL,
    data_column text,
    reason text,
    PRIMARY KEY (job_id, ordinal),
    UNIQUE (job_id, column_name),
    CONSTRAINT data_column_when_used CHECK ((use = 'used') = (data_column IS NOT NULL)),
    CONSTRAINT reason_when_not_read CHECK (reason IS NULL OR use IN ('unknown', 'filled_by_job'))
);
COMMENT ON TABLE public.import_job_column IS
'The columns of an import job''s file, each once, with what the job does with it (dbmsxy). Written when the upload states the file''s header, before any row is read, by admin.import_job_state_file_columns (through public.import_job_accept_upload_columns); never edited afterwards. It is the job''s own column plan: the upload table holds every listed column as uploaded, the data table holds the data columns of the used ones (admin.import_job_prepare), and processing writes only values they give (import.listed_raw_columns). The upload page and the job''s data view read it to show what happens to each column.';
COMMENT ON COLUMN public.import_job_column.job_id IS 'The import job whose file has this column.';
COMMENT ON COLUMN public.import_job_column.ordinal IS 'The column''s place in the file''s header, from 1.';
COMMENT ON COLUMN public.import_job_column.column_name IS 'The header name, trimmed, as the upload table names the column.';
COMMENT ON COLUMN public.import_job_column.use IS 'What the job does with the column (public.import_job_column_use).';
COMMENT ON COLUMN public.import_job_column.data_column IS 'For a used column: the data table column it fills, from the definition''s mapping.';
COMMENT ON COLUMN public.import_job_column.reason IS 'For an unknown or filled_by_job column: why the job does not read it, when the cause is known; shown to the person as is.';

ALTER TABLE public.import_job_column ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.import_job_column TO authenticated;
-- Any signed-in user reads any job's columns, as they read any job (import_job_authenticated_select_all).
-- Rows are written only by admin.import_job_state_file_columns (SECURITY DEFINER).
CREATE POLICY import_job_column_authenticated_select_all ON public.import_job_column
    FOR SELECT TO authenticated USING (true);

CREATE FUNCTION import.file_column_uses(job public.import_job, column_names text[])
RETURNS TABLE (ordinal integer, column_name text, use public.import_job_column_use, data_column text, reason text)
LANGUAGE sql STABLE AS $file_column_uses$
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
                    CASE WHEN jf.step_code = 'valid_time' AND job.time_frame_ident IS NOT NULL
                             THEN format('The job takes its dates from its time frame %s', job.time_frame_ident)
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
$file_column_uses$;
COMMENT ON FUNCTION import.file_column_uses(public.import_job, text[]) IS
'Each column of a file''s header (trimmed, blank names dropped, in file order) with what the job does with it (public.import_job_column_use), read from the job''s definition_snapshot: used when a source column maps it to a data column, ignored when it is a source column the definition skips, filled_by_job when the job fills its data column (<column>_raw) itself, else unknown. The reason names why an unknown or filled_by_job column is not read, when the cause is known. Read by admin.import_job_state_file_columns.';

CREATE FUNCTION admin.import_job_state_file_columns(p_job_id integer, p_column_names text[])
RETURNS SETOF public.import_job_column
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'admin', 'pg_temp'
AS $import_job_state_file_columns$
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
$import_job_state_file_columns$;
COMMENT ON FUNCTION admin.import_job_state_file_columns(integer, text[]) IS
'States the columns of an import job''s file from its header, before any row is read (dbmsxy): refuses a header that names a column twice or lacks what the definition''s strategy requires (import_data_column.file_requires, per step, naming the missing columns and the way out), writes public.import_job_column (each column with its use, import.file_column_uses), and gives the upload table a column for each header column the definition does not name, so the file loads as it is. A header stated again before the rows arrive replaces the list; after that it is refused. The caller must own the job or be an admin. Called through public.import_job_accept_upload_columns and by public.import_job_clone. Returns the job''s columns in file order.';
GRANT EXECUTE ON FUNCTION admin.import_job_state_file_columns(integer, text[]) TO authenticated;

DROP FUNCTION public.import_job_accept_upload_columns(integer, text[]);
CREATE FUNCTION public.import_job_accept_upload_columns(p_job_id integer, p_column_names text[])
RETURNS SETOF public.import_job_column
LANGUAGE sql AS $import_job_accept_upload_columns$
    SELECT * FROM admin.import_job_state_file_columns(p_job_id => p_job_id, p_column_names => p_column_names);
$import_job_accept_upload_columns$;
COMMENT ON FUNCTION public.import_job_accept_upload_columns(integer, text[]) IS
'States the columns of an import job''s file from its header names, before its rows: the upload route calls it with the header before it COPYs the file, and a script before its \copy. Returns the job''s columns (public.import_job_column) with what the job does with each. See admin.import_job_state_file_columns.';
GRANT EXECUTE ON FUNCTION public.import_job_accept_upload_columns(integer, text[]) TO authenticated;

CREATE FUNCTION public.import_job_preview_columns(p_job_id integer, p_column_names text[])
RETURNS TABLE (ordinal integer, column_name text, use public.import_job_column_use, data_column text, reason text)
LANGUAGE sql STABLE AS $import_job_preview_columns$
    SELECT u.*
      FROM public.import_job AS j,
           import.file_column_uses(job => j, column_names => p_column_names) AS u
     WHERE j.id = p_job_id
     ORDER BY u.ordinal;
$import_job_preview_columns$;
COMMENT ON FUNCTION public.import_job_preview_columns(integer, text[]) IS
'What an import job would do with each column of a file''s header, without stating it: the upload page shows it before the person uploads (columns the job does not use, and why). The same answer public.import_job_accept_upload_columns records.';
GRANT EXECUTE ON FUNCTION public.import_job_preview_columns(integer, text[]) TO authenticated;

DROP FUNCTION admin.import_job_keep_ignored_columns(integer, text[]);
DROP TRIGGER import_job_validate_file_requires ON public.import_job;
DROP FUNCTION admin.import_job_check_file_requires();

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
           OR EXISTS (SELECT 1 FROM public.import_job_column AS jc
                       WHERE jc.job_id = job.id AND jc.use = 'used'
                         AND jc.column_name = item.source_column->>'column_name'));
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

CREATE OR REPLACE FUNCTION admin.check_import_job_state_for_insert()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    job_state public.import_job_state;
    job_slug text;
    job_id integer;
    job_has_columns boolean;
BEGIN
    -- Extract job_slug from trigger name (format: tablename_check_state_before_insert)
    -- Using job_slug instead of job_id ensures trigger names are stable across test runs
    -- since slugs are deterministic while job_ids may vary between test runs
    job_slug := TG_ARGV[0]::text;

    SELECT j.id, j.state, EXISTS (SELECT 1 FROM public.import_job_column AS jc WHERE jc.job_id = j.id)
      INTO job_id, job_state, job_has_columns
    FROM public.import_job AS j
    WHERE j.slug = job_slug;

    IF job_state != 'waiting_for_upload' THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) is not in waiting_for_upload state', job_id, job_slug;
    END IF;

    -- The file's columns are stated before its rows (public.import_job_column), so the job knows
    -- what it does with each before any row is read.
    IF NOT job_has_columns THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) has not stated the columns its file carries', job_id, job_slug
            USING HINT = format($$State them before the rows: SELECT public.import_job_accept_upload_columns((SELECT id FROM public.import_job WHERE slug = %L), ARRAY['tax_ident', 'name']); (the header of the file)$$, job_slug);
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
    -- The clone states the source's file columns before its rows (admin.import_job_state_file_columns),
    -- so it reads the file the source read. The definition may have changed since (for example a
    -- statistical variable disabled): the clone's column list says what it now does with each.
    -- Every job with rows has its column list: its upload table refuses rows until it is stated, and
    -- migration 20261201231002 gave a job from before that its upload table's columns.
    IF v_source_upload_table_exists THEN
        RAISE DEBUG '[Job Clone] Copying data from % to %', v_source_job.upload_table_name, v_new_job.upload_table_name;
        SELECT array_agg(jc.column_name ORDER BY jc.ordinal) INTO v_source_columns
        FROM public.import_job_column AS jc
        WHERE jc.job_id = v_source_job.id;
        IF v_source_columns IS NULL THEN
            RAISE EXCEPTION 'Import job % (%) has no stated file columns to clone', v_source_job.id, v_source_job.slug;
        END IF;
        PERFORM admin.import_job_state_file_columns(p_job_id => v_new_job.id, p_column_names => v_source_columns);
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

    -- The data table holds what the job uses: the mapped columns above. A file column the job does
    -- not use stays in the upload table only; the job's column list (public.import_job_column) names it.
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

COMMENT ON FUNCTION import.listed_raw_columns(public.import_job) IS
'The *_raw data-table columns a job gives values for: filled from a used column of its file (public.import_job_column), or given by the definition or job itself (a fixed value, a job default). Processing writes only values these columns give.';
COMMENT ON FUNCTION import.empty_cell_clear_columns(public.import_job) IS
'The *_raw data-table columns whose empty cell clears the stored value of an existing unit, per import_job.empty_cells: none for patch, the data column of every used column of the file (public.import_job_column) for upsert.';

-- Every job that has an upload table gets its column list: a job that stated its file's columns gets
-- that header, a job from before jobs stated them (it may hold rows) gets every column of its upload
-- table, which is what it read. Each is read against the job's own definition snapshot. Data columns an
-- earlier upload added for an unused column (purpose 'ignored', STATBUS-545) stay in that job's data
-- table as they were.
INSERT INTO public.import_job_column (job_id, ordinal, column_name, use, data_column, reason)
SELECT j.id, u.ordinal, u.column_name, u.use, u.data_column, u.reason
  FROM public.import_job AS j
 CROSS JOIN LATERAL import.file_column_uses(
           job => j,
           column_names => COALESCE(j.upload_columns,
                                    ARRAY(SELECT a.attname::text
                                            FROM pg_catalog.pg_attribute AS a
                                           WHERE a.attrelid = to_regclass(format('public.%I', j.upload_table_name))
                                             AND a.attnum > 0 AND NOT a.attisdropped AND a.attname <> 'row_id'
                                           ORDER BY a.attnum))) AS u
 WHERE j.upload_columns IS NOT NULL
    OR to_regclass(format('public.%I', j.upload_table_name)) IS NOT NULL;

ALTER TABLE public.import_job DROP COLUMN upload_columns;

END;
