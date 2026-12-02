-- dbmsxy 1b (check 11): an import job merges each unit once, in its answer to empty cells: patch
-- ("Empty keeps") or upsert ("Empty clears"). The merge source carries the columns the file gives, so
-- a column the file does not have is untouched. Status has a column default (owner 2026-12-01 14:09):
-- a new unit, or a stretch an import adds, takes the default status, and a unit's stored statuses stay;
-- so the step that put stored statuses back after the merge, and the pass that cleared empty cells
-- after it, go.
BEGIN;

-- The status a unit has when it is given none: the enabled status marked assigned_by_default
-- (at most one, ix_status_only_one_assigned_by_default).
CREATE FUNCTION public.status_assigned_by_default()
RETURNS integer
LANGUAGE sql
STABLE
AS $status_assigned_by_default$
    SELECT s.id FROM public.status AS s WHERE s.assigned_by_default AND s.enabled;
$status_assigned_by_default$;
COMMENT ON FUNCTION public.status_assigned_by_default() IS
'The status a unit has when it is given none: the enabled status marked assigned_by_default. The column default of legal_unit.status_id and establishment.status_id, so a new unit, and a stretch an import adds to a unit''s timeline, take it, while the unit''s stored statuses elsewhere stay.';

ALTER TABLE public.legal_unit ALTER COLUMN status_id SET DEFAULT public.status_assigned_by_default();
ALTER TABLE public.establishment ALTER COLUMN status_id SET DEFAULT public.status_assigned_by_default();
COMMENT ON COLUMN public.legal_unit.status_id IS
'The unit''s status in this period. Defaults to public.status_assigned_by_default(), so an insert or an import that gives no status takes the default status, and an import that does not give status leaves the stored statuses as they are.';
COMMENT ON COLUMN public.establishment.status_id IS
'The unit''s status in this period. Defaults to public.status_assigned_by_default(), so an insert or an import that gives no status takes the default status, and an import that does not give status leaves the stored statuses as they are.';

DROP PROCEDURE import.keep_stored_status(public.import_job, integer, regclass, text, text);
DROP PROCEDURE import.clear_empty_cells(public.import_job, integer, regclass, text, text);
DROP FUNCTION import.patch_source_column(text, text, text[], text[], text);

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
    -- Country defaulting expressions: when source is NULL/empty AND the OWN-branch address parts
    -- are present, default to settings.country_id. Defined once (branch-agnostic) so each call
    -- writes both physical_country_id and postal_country_id consistently — preventing the next
    -- branch's run from clobbering the defaulted value.
    v_physical_country_id_expr TEXT;
    v_postal_country_id_expr TEXT;

    -- For coordinate validation
    v_coord_cast_error_json_expr_sql TEXT;
    v_coord_range_error_json_expr_sql TEXT;
    v_postal_coord_present_error_json_expr_sql TEXT := $$'{}'::jsonb$$; -- Default to SQL literal for empty JSONB
    v_coord_invalid_value_json_expr_sql TEXT;
    v_any_coord_error_condition_sql TEXT;
    -- dbmsxy: coordinates whose country nothing gives (no country, region or address, no stored location).
    v_coordinates_without_country_sql TEXT := 'false';
    -- The unit id column of the job's mode, to find the unit's stored physical location.
    v_unit_id_column TEXT;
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
        CASE WHEN NULLIF(dt.physical_country_iso_2_raw, '') IS NULL
                  AND (NULLIF(dt.physical_address_part1_raw, '') IS NOT NULL
                       OR NULLIF(dt.physical_address_part2_raw, '') IS NOT NULL
                       OR NULLIF(dt.physical_address_part3_raw, '') IS NOT NULL
                       OR NULLIF(dt.physical_postcode_raw, '') IS NOT NULL
                       OR NULLIF(dt.physical_postplace_raw, '') IS NOT NULL
                       OR NULLIF(dt.physical_region_code_raw, '') IS NOT NULL)
             THEN %1$L::INTEGER
             ELSE l.resolved_physical_country_id
        END
    $$, v_default_country_id);
    v_postal_country_id_expr := format($$
        CASE WHEN NULLIF(dt.postal_country_iso_2_raw, '') IS NULL
                  AND (NULLIF(dt.postal_address_part1_raw, '') IS NOT NULL
                       OR NULLIF(dt.postal_address_part2_raw, '') IS NOT NULL
                       OR NULLIF(dt.postal_address_part3_raw, '') IS NOT NULL
                       OR NULLIF(dt.postal_postcode_raw, '') IS NOT NULL
                       OR NULLIF(dt.postal_postplace_raw, '') IS NOT NULL
                       OR NULLIF(dt.postal_region_code_raw, '') IS NOT NULL)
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
        -- A row gives coordinates but nothing that gives the country (no country or region code, no
        -- other address part, which defaults the country), and the unit has no stored physical
        -- location whose country stays.
        v_coordinates_without_country_sql := format($$
            (NULLIF(dt.latitude_raw, '') IS NOT NULL OR NULLIF(dt.longitude_raw, '') IS NOT NULL)
            AND NULLIF(dt.physical_country_iso_2_raw, '') IS NULL
            AND NOT (%1$s)
            AND NOT l.has_stored_physical_location
        $$, v_address_present_condition_sql);
        -- Fatal conditions (mutually exclusive on a single row):
        --   (a) Country code supplied + invalid + address present → unprincipled, can't store.
        --   (b) Region supplied + country resolved as foreign → unprincipled (region is domestic-only).
        --   (c) Coordinates with no country: a point alone never gives a country (dbmsxy, owner
        --       2026-12-01). The country comes from the row's region or country code, or from the
        --       unit's stored physical location; with none of them the row cannot be stored.
        v_fatal_error_condition_sql := format($$(
            (%2$s AND NULLIF(dt.physical_country_iso_2_raw, '') IS NOT NULL AND l.resolved_physical_country_id IS NULL)
            OR
            (dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_country_id IS NOT NULL AND l.resolved_physical_country_id IS DISTINCT FROM %1$L)
            OR
            (%3$s)
        )$$, v_default_country_id, v_address_present_condition_sql, v_coordinates_without_country_sql);
        v_fatal_error_json_expr_sql := format($$
            jsonb_strip_nulls(jsonb_build_object(
                'physical_country_iso_2_raw',
                CASE WHEN (%2$s AND NULLIF(dt.physical_country_iso_2_raw, '') IS NOT NULL AND l.resolved_physical_country_id IS NULL)
                     THEN 'Country is required and must be valid when other physical address details are provided.'
                     ELSE NULL END,
                'physical_region_code_raw',
                CASE WHEN (dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_country_id IS NOT NULL AND l.resolved_physical_country_id IS DISTINCT FROM %1$L)
                     THEN 'Region can only be supplied for the domestic country.'
                     ELSE NULL END,
                'latitude_raw',
                CASE WHEN (%3$s)
                     THEN 'The coordinates need a country: add physical_region_code or physical_country_iso_2 to the file.'
                     ELSE NULL END
            ))
        $$, v_default_country_id, v_address_present_condition_sql, v_coordinates_without_country_sql);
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
            (l.altitude_error_msg IS NOT NULL) OR (l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0)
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
    -- The unit id of the job's mode finds the unit's stored physical location (has_stored_physical_location).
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
            dt.%2$I AS unit_id
        FROM %1$I dt
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip';
    $$, v_data_table_name /* %1$I */, v_unit_id_column /* %2$I */);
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
                -- The unit already has a physical location, whose country stays (dbmsxy). Only
                -- looked up for a row with coordinates, as only those need it.
                (NULLIF(bd.latitude_raw, '') IS NOT NULL OR NULLIF(bd.longitude_raw, '') IS NOT NULL)
                AND bd.unit_id IS NOT NULL
                AND EXISTS (SELECT 1 FROM public.location AS sl
                             WHERE sl.type = 'physical' AND sl.%17$I = bd.unit_id) AS has_stored_physical_location
            FROM t_batch_data bd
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
        v_unknown_cleared_code_json_sql             /* %19$s (the error naming it) */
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
            WHEN v_definition.strategy IN ('update_only', 'replace_only') AND v_job.empty_cells = 'upsert' THEN 'UPDATE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_definition.strategy IN ('update_only', 'replace_only') THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.empty_cells = 'upsert' THEN 'MERGE_ENTITY_UPSERT'::sql_saga.temporal_merge_mode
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
            WHEN v_definition.strategy IN ('update_only', 'replace_only') AND v_job.empty_cells = 'upsert' THEN 'UPDATE_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_definition.strategy IN ('update_only', 'replace_only') THEN 'PATCH_FOR_PORTION_OF'::sql_saga.temporal_merge_mode
            WHEN v_job.empty_cells = 'upsert' THEN 'MERGE_ENTITY_UPSERT'::sql_saga.temporal_merge_mode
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

COMMENT ON COLUMN public.import_job.empty_cells_cleared_count IS
'How many stored values of existing units the job clears through empty cells under Empty clears (empty_cells upsert), and how many units an empty status cell returns to the default status, counted when analysis completes (import.count_empty_cells_cleared), so the review can show it before processing. NULL until analysis completes.';

END;
