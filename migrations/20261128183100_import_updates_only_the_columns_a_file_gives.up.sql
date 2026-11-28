-- Migration 20261128183100: import updates only the columns a file gives
BEGIN;

CREATE TYPE public.import_empty_cells AS ENUM ('keep', 'clear', 'per_column');
COMMENT ON TYPE public.import_empty_cells IS
'What a blank cell in a column the file carries does to the value stored for an existing unit. keep: the stored value stays; clear: the stored value is cleared, in every listed column; per_column: only the columns in import_job.empty_cells_clear_columns are cleared, the others keep. A required value (a unit''s name, its status, an establishment''s legal unit) is never cleared. The person importing chooses; no strategy implies it.';

ALTER TABLE public.import_job
    ADD COLUMN upload_columns text[],
    ADD COLUMN empty_cells public.import_empty_cells NOT NULL DEFAULT 'keep',
    ADD COLUMN empty_cells_clear_columns text[],
    ADD COLUMN empty_cells_cleared_count integer,
    ADD CONSTRAINT import_job_empty_cells_clear_columns_with_per_column CHECK (
        (empty_cells = 'per_column') = (empty_cells_clear_columns IS NOT NULL)
        AND (empty_cells_clear_columns IS NULL OR cardinality(empty_cells_clear_columns) > 0)
    ),
    ADD CONSTRAINT import_job_empty_cells_clear_columns_are_upload_columns CHECK (
        empty_cells_clear_columns IS NULL OR upload_columns IS NULL OR empty_cells_clear_columns <@ upload_columns
    );

COMMENT ON COLUMN public.import_job.upload_columns IS
'The columns of the upload table the file carries, stated before its rows arrive (the browser sets it from the header row; a script sets it with UPDATE public.import_job SET upload_columns = ARRAY[...] WHERE slug = ...). NULL means not stated yet, and the upload table refuses rows (admin.check_import_job_state_for_insert). Processing writes only values the listed columns give: a column the file does not carry keeps the stored value (import.patch_source_column).';
COMMENT ON COLUMN public.import_job.empty_cells IS
'What a blank cell in a listed column does to a stored value of an existing unit; see the type public.import_empty_cells. Default keep.';
COMMENT ON COLUMN public.import_job.empty_cells_clear_columns IS
'With empty_cells = per_column: the upload columns whose blank cells clear the stored value; a non-empty subset of upload_columns. NULL for keep and clear.';
COMMENT ON COLUMN public.import_job.empty_cells_cleared_count IS
'How many stored values of existing units the job clears through blank cells (empty_cells), counted when analysis completes (import.count_empty_cells_cleared), so the review can show it before processing. NULL until analysis completes.';

-- The data-table columns (*_raw) whose values the job gives: those mapped from a listed upload
-- column, and those the job or definition gives itself (a fixed value or a job default).
CREATE FUNCTION import.listed_raw_columns(job public.import_job)
RETURNS text[]
LANGUAGE sql STABLE
AS $listed_raw_columns$
    SELECT COALESCE(array_agg(DISTINCT item.target_data_column->>'column_name'), ARRAY[]::text[])
    FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
         AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
    WHERE item.target_data_column->>'purpose' = 'source_input'
      AND (item.mapping->>'source_value' IS NOT NULL
           OR item.mapping->>'source_expression' IS NOT NULL
           OR (item.source_column->>'column_name') = ANY (job.upload_columns));
$listed_raw_columns$;
COMMENT ON FUNCTION import.listed_raw_columns(public.import_job) IS
'The *_raw data-table columns a job gives values for: mapped from a column in import_job.upload_columns, or given by the definition or job itself (a fixed value, a job default). Processing writes only values these columns give.';

-- The *_raw columns whose blank cell clears a stored value, per import_job.empty_cells.
CREATE FUNCTION import.empty_cell_clear_columns(job public.import_job)
RETURNS text[]
LANGUAGE sql STABLE
AS $empty_cell_clear_columns$
    SELECT CASE job.empty_cells
        WHEN 'keep' THEN ARRAY[]::text[]
        WHEN 'clear' THEN (
            SELECT COALESCE(array_agg(DISTINCT item.target_data_column->>'column_name'), ARRAY[]::text[])
            FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
                 AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
            WHERE item.target_data_column->>'purpose' = 'source_input'
              AND (item.source_column->>'column_name') = ANY (job.upload_columns))
        WHEN 'per_column' THEN (
            SELECT COALESCE(array_agg(DISTINCT item.target_data_column->>'column_name'), ARRAY[]::text[])
            FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
                 AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
            WHERE item.target_data_column->>'purpose' = 'source_input'
              AND (item.source_column->>'column_name') = ANY (job.empty_cells_clear_columns)
              AND (item.source_column->>'column_name') = ANY (job.upload_columns))
    END;
$empty_cell_clear_columns$;
COMMENT ON FUNCTION import.empty_cell_clear_columns(public.import_job) IS
'The *_raw data-table columns whose blank cell clears the stored value of an existing unit, per import_job.empty_cells: none for keep, every listed column for clear, the columns of empty_cells_clear_columns for per_column.';

-- The source expression for one payload column of a unit merge (import.process_legal_unit,
-- import.process_establishment). A new unit (no id yet) takes the analysed value, defaults
-- included. An existing unit takes it only where a listed raw column has a value in that row;
-- elsewhere NULL, which the PATCH merge modes read as "keep the stored value".
CREATE FUNCTION import.patch_source_column(p_column text, p_id_column text, p_raw_columns text[], p_listed text[], p_gap_fallback text DEFAULT NULL)
RETURNS text
LANGUAGE sql IMMUTABLE
AS $patch_source_column$
    SELECT format('CASE WHEN dt.%1$I IS NULL%2$s THEN dt.%3$I%4$s END AS %3$I',
        p_id_column,
        COALESCE((SELECT string_agg(format(' OR dt.%I IS NOT NULL', r), '' ORDER BY r)
                  FROM unnest(p_raw_columns) AS r WHERE r = ANY (p_listed)), ''),
        p_column,
        -- A required value of a row reaching outside the unit's stored timeline: the merge
        -- inserts that stretch, which needs the value (import.keep_stored_status computes it).
        CASE WHEN p_gap_fallback IS NOT NULL
             THEN format(' ELSE %1$s', p_gap_fallback) ELSE '' END);
$patch_source_column$;
COMMENT ON FUNCTION import.patch_source_column(text, text, text[], text[], text) IS
'SQL for one payload column of a unit merge source: the analysed value for a new unit (id column NULL), else the value only where one of its listed raw columns has a value in the row, else NULL. Merged with a PATCH mode, NULL keeps the stored value, so a column the file does not carry, or a blank cell, never changes a stored value; import.clear_empty_cells clears blanks the job chose to clear. p_gap_fallback (only status) is the value for a row reaching outside the unit''s stored timeline, from import.keep_stored_status.';

-- Around a unit merge: a row of an existing unit that gives no status and reaches outside the
-- unit's stored timeline needs a status for the stretch the merge adds: the unit's stored status
-- nearest the row. 'capture' (before the source view is built) computes, once per batch from each
-- unit's timeline, that fallback per row (temp_status_fallback, read by the source view through its index, which keeps the view updatable) and the
-- stored status of the stretches the row covers (temp_kept_status); 'restore' (after the merge)
-- puts those back, so the fallback lands only on the added stretches.
CREATE PROCEDURE import.keep_stored_status(job public.import_job, p_batch_seq integer, p_target regclass, p_id_column text, p_phase text)
LANGUAGE plpgsql
AS $keep_stored_status$
DECLARE
    v_status_given text;
BEGIN
    IF p_phase = 'capture' THEN
        IF to_regclass('pg_temp.temp_unit_timeline') IS NOT NULL THEN DROP TABLE temp_unit_timeline; END IF;
        -- The source views read temp_status_fallback, so it lives for the session; they are
        -- rebuilt after this capture, so drop them first.
        IF to_regclass('pg_temp.temp_lu_source_view') IS NOT NULL THEN DROP VIEW pg_temp.temp_lu_source_view; END IF;
        IF to_regclass('pg_temp.temp_es_source_view') IS NOT NULL THEN DROP VIEW pg_temp.temp_es_source_view; END IF;
        IF to_regclass('pg_temp.temp_status_fallback') IS NOT NULL THEN DROP TABLE temp_status_fallback; END IF;
        IF to_regclass('pg_temp.temp_kept_status') IS NOT NULL THEN DROP TABLE temp_kept_status; END IF;
        -- A definition without the status step gives no status in any row.
        v_status_given := CASE WHEN EXISTS (
                SELECT 1 FROM pg_catalog.pg_attribute AS a
                 WHERE a.attrelid = format('public.%I', job.data_table_name)::regclass
                   AND a.attname = 'status_code_raw' AND NOT a.attisdropped)
            THEN 'dt.status_code_raw IS NOT NULL' ELSE 'false' END;

        -- The stored timeline, once, of each unit a row without a status names.
        EXECUTE format($$
            CREATE TEMP TABLE temp_unit_timeline ON COMMIT DROP AS
            SELECT u.id, range_agg(u.valid_range) AS timeline
              FROM %2$s AS u
             WHERE u.id IN (SELECT dt.%3$I FROM public.%1$I AS dt
                             WHERE dt.batch_seq = $1 AND dt.action = 'use' AND dt.%3$I IS NOT NULL AND NOT (%4$s))
             GROUP BY u.id;
        $$, job.data_table_name /* %1$I */, p_target /* %2$s */, p_id_column /* %3$I */, v_status_given /* %4$s */)
        USING p_batch_seq;

        EXECUTE format($$
            CREATE TEMP TABLE temp_status_fallback AS
            SELECT DISTINCT ON (dt.row_id) dt.row_id AS data_row_id, u.status_id
              FROM public.%1$I AS dt
              JOIN temp_unit_timeline AS ut ON ut.id = dt.%3$I
              JOIN %2$s AS u ON u.id = dt.%3$I
             WHERE dt.batch_seq = $1 AND dt.action = 'use'
               AND NOT (%4$s)
               AND NOT (daterange(dt.valid_from, dt.valid_until) <@ ut.timeline)
             ORDER BY dt.row_id, abs(u.valid_from - dt.valid_from), u.valid_from;
        $$, job.data_table_name /* %1$I */, p_target /* %2$s */, p_id_column /* %3$I */, v_status_given /* %4$s */)
        USING p_batch_seq;
        CREATE UNIQUE INDEX ON temp_status_fallback (data_row_id);

        -- The stored status of the stretches those rows already cover, edited by the row's job.
        EXECUTE format($$
            CREATE TEMP TABLE temp_kept_status ON COMMIT DROP AS
            SELECT row_number() OVER (ORDER BY u.id, u.valid_from, dt.row_id) AS row_id,
                   u.id,
                   greatest(u.valid_from, dt.valid_from) AS valid_from,
                   least(u.valid_until, dt.valid_until) AS valid_until,
                   u.status_id, dt.edit_by_user_id, dt.edit_at, dt.edit_comment
              FROM temp_status_fallback AS sf
              JOIN public.%1$I AS dt ON dt.row_id = sf.data_row_id
              JOIN %2$s AS u ON u.id = dt.%3$I
               AND public.from_until_overlaps(u.valid_from, u.valid_until, dt.valid_from, dt.valid_until);
        $$, job.data_table_name /* %1$I */, p_target /* %2$s */, p_id_column /* %3$I */);
    ELSIF p_phase = 'restore' THEN
        IF NOT EXISTS (SELECT 1 FROM temp_kept_status) THEN
            RETURN;
        END IF;
        CALL sql_saga.temporal_merge(
            target_table => p_target,
            source_table => 'temp_kept_status'::regclass,
            primary_identity_columns => ARRAY['id'],
            mode => 'PATCH_FOR_PORTION_OF',
            row_id_column => 'row_id'
        );
    ELSE
        RAISE EXCEPTION 'import.keep_stored_status: unknown phase %', p_phase;
    END IF;
END;
$keep_stored_status$;
COMMENT ON PROCEDURE import.keep_stored_status(public.import_job, integer, regclass, text, text) IS
'Around a unit merge (import.process_legal_unit, import.process_establishment). capture, before the source view: from each batch unit''s stored timeline (computed once), the status a row without one needs for the stretch the merge adds (temp_status_fallback, the stored status nearest the row) and the stored status of the stretches it covers (temp_kept_status). restore, after the merge: puts the covered stretches'' status back, with the row''s edit_by_user_id/edit_at/edit_comment, so the fallback lands only on the added stretches.';

-- Pass 2 of a unit merge: clear the stored value where a blank cell in a column the job
-- chose to clear (import.empty_cell_clear_columns) meets an existing unit.
CREATE PROCEDURE import.clear_empty_cells(job public.import_job, p_batch_seq integer, p_target regclass, p_id_column text, p_error_key text)
LANGUAGE plpgsql
AS $clear_empty_cells$
DECLARE
    v_clear_raw text[] := import.empty_cell_clear_columns(job);
    v_columns text[];
    v_select text;
    v_blank text;
    v_sql text;
BEGIN
    SELECT array_agg(c.key ORDER BY c.key),
           string_agg(format('CASE WHEN %1$s THEN NULL ELSE dt.%2$I END AS %2$I',
                (SELECT string_agg(format('dt.%I IS NULL', r), ' AND ') FROM jsonb_array_elements_text(c.value) AS r),
                c.key), ', ' ORDER BY c.key),
           string_agg('(' || (SELECT string_agg(format('dt.%I IS NULL', r), ' AND ') FROM jsonb_array_elements_text(c.value) AS r) || ')', ' OR ')
      INTO v_columns, v_select, v_blank
      FROM jsonb_each(import.clearable_unit_columns(p_target)) AS c
     WHERE EXISTS (SELECT 1 FROM jsonb_array_elements_text(c.value) AS r WHERE r = ANY (v_clear_raw));
    IF v_columns IS NULL THEN
        RETURN;
    END IF;

    IF to_regclass('pg_temp.temp_clear_empty_cells_source') IS NOT NULL THEN DROP TABLE temp_clear_empty_cells_source; END IF;
    v_sql := format($$
        CREATE TEMP TABLE temp_clear_empty_cells_source ON COMMIT DROP AS
        SELECT dt.row_id AS data_row_id, dt.%1$I AS id, dt.valid_from, dt.valid_to, dt.valid_until,
               %2$s,
               dt.edit_by_user_id, dt.edit_at, dt.edit_comment
        FROM public.%3$I AS dt
        WHERE dt.batch_seq = $1 AND dt.action = 'use' AND dt.%1$I IS NOT NULL
          AND NOT dt.errors ? %4$L
          AND (%5$s);
    $$, p_id_column /* %1$I */, v_select /* %2$s */, job.data_table_name /* %3$I */, p_error_key /* %4$L */, v_blank /* %5$s */);
    EXECUTE v_sql USING p_batch_seq;
    IF NOT FOUND THEN
        RETURN;
    END IF;

    CALL sql_saga.temporal_merge(
        target_table => p_target,
        source_table => 'temp_clear_empty_cells_source'::regclass,
        primary_identity_columns => ARRAY['id'],
        mode => 'UPDATE_FOR_PORTION_OF',
        row_id_column => 'data_row_id'
    );

    EXECUTE format($$
        UPDATE public.%1$I AS dt
           SET errors = dt.errors || jsonb_build_object(%2$L, f.error_message),
               state = 'error'::public.import_data_state
          FROM pg_temp.temporal_merge_feedback AS f
         WHERE f.status = 'ERROR' AND dt.row_id = f.source_row_id;
    $$, job.data_table_name /* %1$I */, p_error_key /* %2$L */);
END;
$clear_empty_cells$;
COMMENT ON PROCEDURE import.clear_empty_cells(public.import_job, integer, regclass, text, text) IS
'Second pass of a unit merge: for rows of existing units with a blank cell in a column the job chose to clear (import.empty_cell_clear_columns), sets the stored value to NULL for the row''s period (UPDATE_FOR_PORTION_OF over only the clearable columns, import.clearable_unit_columns; a required value is never among them).';

-- The clearable columns of each unit table: nullable values an import step fills from a raw column.
-- Shared by processing (import.clear_empty_cells) and the review count (import.count_empty_cells_cleared).
CREATE FUNCTION import.clearable_unit_columns(p_target regclass)
RETURNS jsonb
LANGUAGE sql IMMUTABLE
AS $clearable_unit_columns$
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
$clearable_unit_columns$;
COMMENT ON FUNCTION import.clearable_unit_columns(regclass) IS
'The columns of a unit table (legal_unit, establishment) a blank cell may clear, with the raw data-table columns that fill each. Name, status and the unit''s links are required and absent, so they are never cleared.';

CREATE FUNCTION import.count_empty_cells_cleared(job public.import_job)
RETURNS integer
LANGUAGE plpgsql STABLE
AS $count_empty_cells_cleared$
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

    IF v_parts IS NULL THEN
        RETURN 0;
    END IF;
    EXECUTE format('SELECT COALESCE(sum(n), 0)::integer FROM (%s) AS parts(n)', v_parts) INTO v_count;
    RETURN v_count;
END;
$count_empty_cells_cleared$;
COMMENT ON FUNCTION import.count_empty_cells_cleared(public.import_job) IS
'How many stored values of existing units the job clears: per data row and clearable column (import.clearable_unit_columns) the job chose to clear, a blank cell where the unit holds a value during the row''s period. Stored in import_job.empty_cells_cleared_count when analysis completes.';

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

    RAISE DEBUG '[Job %] process_legal_unit: Operation Type: %, User ID: %', p_job_id, v_definition.strategy, v_edit_by_user_id;

    -- Create an updatable view over the batch data. This avoids copying data to a temp table
    -- and allows sql_saga to write feedback and generated IDs directly back to the main data table.
    -- Each payload column of an existing unit carries a value only where the file gives one
    -- (import.patch_source_column); elsewhere NULL, which the PATCH merge keeps as stored.
    v_listed := import.listed_raw_columns(v_job);
    CALL import.keep_stored_status(v_job, p_batch_seq, 'public.legal_unit'::regclass, 'legal_unit_id', 'capture');
    v_sql := format($$
        CREATE TEMP VIEW temp_lu_source_view AS
        SELECT
            dt.row_id AS data_row_id,
            dt.founding_row_id,
            dt.legal_unit_id AS id,
            %3$s,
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
        concat_ws(', ',
            import.patch_source_column('name', 'legal_unit_id', ARRAY['name_raw'], v_listed),
            import.patch_source_column('birth_date', 'legal_unit_id', ARRAY['birth_date_raw'], v_listed),
            import.patch_source_column('death_date', 'legal_unit_id', ARRAY['death_date_raw'], v_listed),
            import.patch_source_column('sector_id', 'legal_unit_id', ARRAY['sector_code_raw'], v_listed),
            import.patch_source_column('unit_size_id', 'legal_unit_id', ARRAY['unit_size_code_raw'], v_listed),
            import.patch_source_column('status_id', 'legal_unit_id', ARRAY['status_code_raw'], v_listed, '(SELECT sf.status_id FROM temp_status_fallback AS sf WHERE sf.data_row_id = dt.row_id)'),
            import.patch_source_column('legal_form_id', 'legal_unit_id', ARRAY['legal_form_code_raw'], v_listed),
            import.patch_source_column('data_source_id', 'legal_unit_id', ARRAY['data_source_code_raw'], v_listed)) /* %3$s */);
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
        -- Determine merge mode from job strategy: always a PATCH mode, so a NULL in the source
        -- (a column the file does not carry, or a blank cell) keeps the stored value. Clearing
        -- blanks is the job's choice (public.import_job.empty_cells), done by import.clear_empty_cells.
        -- Strategies that may insert merge the entity; update_only and replace_only act on the
        -- portion of time of units that exist.
        v_merge_mode := CASE v_definition.strategy
            WHEN 'replace_only' THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN 'update_only' THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- insert_or_replace, insert_or_update, insert_only
        END;
        RAISE DEBUG '[Job %] process_legal_unit: Determined merge mode % from strategy %', p_job_id, v_merge_mode, v_definition.strategy;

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

        CALL import.keep_stored_status(v_job, p_batch_seq, 'public.legal_unit'::regclass, 'legal_unit_id', 'restore');
        CALL import.clear_empty_cells(v_job, p_batch_seq, 'public.legal_unit'::regclass, 'legal_unit_id', 'legal_unit');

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
    -- Each payload column of an existing establishment carries a value only where the file gives
    -- one (import.patch_source_column); elsewhere NULL, which the PATCH merge keeps as stored.
    v_listed := import.listed_raw_columns(v_job);
    CALL import.keep_stored_status(v_job, p_batch_seq, 'public.establishment'::regclass, 'establishment_id', 'capture');
    v_payload := concat_ws(', ',
        import.patch_source_column('name', 'establishment_id', ARRAY['name_raw'], v_listed),
        import.patch_source_column('birth_date', 'establishment_id', ARRAY['birth_date_raw'], v_listed),
        import.patch_source_column('death_date', 'establishment_id', ARRAY['death_date_raw'], v_listed),
        import.patch_source_column('sector_id', 'establishment_id', ARRAY['sector_code_raw'], v_listed),
        import.patch_source_column('unit_size_id', 'establishment_id', ARRAY['unit_size_code_raw'], v_listed),
        import.patch_source_column('status_id', 'establishment_id', ARRAY['status_code_raw'], v_listed, '(SELECT sf.status_id FROM temp_status_fallback AS sf WHERE sf.data_row_id = dt.row_id)'),
        import.patch_source_column('data_source_id', 'establishment_id', ARRAY['data_source_code_raw'], v_listed));
    IF v_job_mode = 'establishment_formal' THEN
        v_select_list := format($$
            dt.row_id AS data_row_id, dt.founding_row_id,
            %1$s,
            dt.valid_from, dt.valid_to, dt.valid_until,
            %2$s,
            dt.establishment_id AS id,
            dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
            dt.errors,
            dt.merge_status
        $$,
            concat_ws(', ',
                import.patch_source_column('legal_unit_id', 'establishment_id', ARRAY['legal_unit_tax_ident_raw', 'legal_unit_stat_ident_raw'], v_listed),
                import.patch_source_column('primary_for_legal_unit', 'establishment_id', ARRAY['legal_unit_tax_ident_raw', 'legal_unit_stat_ident_raw'], v_listed)) /* %1$s */,
            v_payload /* %2$s */);
    ELSIF v_job_mode = 'establishment_informal' THEN
        v_select_list := format($$
            dt.row_id AS data_row_id, dt.founding_row_id,
            dt.enterprise_id,
            dt.primary_for_enterprise,
            dt.valid_from, dt.valid_to, dt.valid_until,
            %1$s,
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
        -- Determine merge mode from job strategy, as for legal units (import.process_legal_unit):
        -- always a PATCH mode, so a NULL in the source keeps the stored value; clearing blanks is
        -- the job's choice (public.import_job.empty_cells), done by import.clear_empty_cells.
        v_merge_mode := CASE v_definition.strategy
            WHEN 'replace_only' THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN 'update_only' THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode -- insert_or_replace, insert_or_update, insert_only
        END;
        RAISE DEBUG '[Job %] process_establishment: Determined merge mode % from strategy %', p_job_id, v_merge_mode, v_definition.strategy;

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

        CALL import.keep_stored_status(v_job, p_batch_seq, 'public.establishment'::regclass, 'establishment_id', 'restore');
        CALL import.clear_empty_cells(v_job, p_batch_seq, 'public.establishment'::regclass, 'establishment_id', 'establishment');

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
    v_duration_ms := (EXTRACT(EPOCH FROM (clock_timestamp() - v_start_time)) * 1000);
    RAISE DEBUG '[Job %] process_establishment (Batch): Finished in % ms. Success: %, Errors: %', p_job_id, round(v_duration_ms, 2), v_update_count, v_error_count;
END;
$procedure$
;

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
BEGIN
    SELECT * INTO job FROM public.import_job WHERE id = job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', job_id;
    END IF;

    -- Capture baseline for delta calculation
    v_old_state := job.state;
    v_error_count_before := COALESCE(job.error_count, 0);
    v_warning_count_before := COALESCE(job.warning_count, 0);

    PERFORM admin.set_import_job_user_context(job_id);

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

                should_reschedule := admin.import_job_analysis_phase(job);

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

                    IF job.review IS TRUE
                       OR (job.review IS NULL AND v_error_count > 0)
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
            BEGIN
                RAISE DEBUG '[Job %] Approved, transitioning to processing_data.', job_id;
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

                should_reschedule := admin.import_job_processing_phase(job);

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

END;
