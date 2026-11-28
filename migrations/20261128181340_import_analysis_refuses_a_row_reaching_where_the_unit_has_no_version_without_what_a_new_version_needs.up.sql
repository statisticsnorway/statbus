-- Migration 20261128181340: import analysis refuses a row for an existing unit that reaches a stretch
-- the unit has no version for (a gap, or after its last one) without what a new version needs (2tsdqp).
BEGIN;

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

    v_sql := format($$
        UPDATE %1$I dt SET
            action = 'skip'::public.import_row_action_type,
            last_completed_priority = %2$L
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip'
          AND NULLIF(dt.name_raw, '') IS NULL
          AND NULLIF(dt.legal_form_code_raw, '') IS NULL
          AND NULLIF(dt.sector_code_raw, '') IS NULL
          AND NULLIF(dt.unit_size_code_raw, '') IS NULL
          AND NULLIF(dt.birth_date_raw, '') IS NULL
          AND NULLIF(dt.death_date_raw, '') IS NULL
          AND dt.status_id IS NULL; -- status_id is resolved from status_code_raw in a prior step
    $$, v_data_table_name, v_step.priority);
    EXECUTE v_sql USING p_batch_seq;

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
                        WHEN l.needs_name_before IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.needs_name_in IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.status_id IS NULL THEN 'error'::public.import_data_state
                        ELSE 'analysing'::public.import_data_state
                    END,
            action = CASE
                        WHEN l.legal_unit_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.needs_name_before IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.needs_name_in IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.status_id IS NULL THEN 'skip'::public.import_row_action_type
                        ELSE dt.action
                     END,
            errors = CASE
                        WHEN l.legal_unit_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw', 'Missing required name for legal unit.')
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
                        WHEN l.status_id IS NULL THEN
                            dt.errors || jsonb_build_object('status_code_raw', 'Status code could not be resolved and is required for this operation.')
                        ELSE
                            dt.errors - %2$L::TEXT[]
                    END,
            warnings = CASE
                                WHEN (l.operation = 'update' OR NULLIF(trim(l.name), '') IS NOT NULL) AND l.status_id IS NOT NULL THEN
                                    jsonb_strip_nulls(
                                     (dt.warnings - %3$L::TEXT[]) ||
                                     jsonb_build_object('legal_form_code_raw', CASE WHEN NULLIF(l.legal_form_code, '') IS NOT NULL AND l.resolved_legal_form_id IS NULL THEN l.legal_form_code ELSE NULL END) ||
                                     jsonb_build_object('sector_code_raw', CASE WHEN NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN l.sector_code ELSE NULL END) ||
                                     jsonb_build_object('unit_size_code_raw', CASE WHEN NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN l.unit_size_code ELSE NULL END) ||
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
        v_warning_keys_arr            -- %3$L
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
                        WHEN l.incomplete_before IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.incomplete_in IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL THEN 'error'::public.import_data_state
                        WHEN l.status_id IS NULL THEN 'error'::public.import_data_state
                        ELSE 'analysing'::public.import_data_state
                    END,
            action = CASE
                        WHEN l.establishment_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.incomplete_before IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.incomplete_in IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL THEN 'skip'::public.import_row_action_type
                        WHEN l.status_id IS NULL THEN 'skip'::public.import_row_action_type
                        ELSE dt.action
                     END,
            errors = CASE
                        WHEN l.establishment_id IS NULL AND NULLIF(trim(l.name), '') IS NULL THEN
                            dt.errors || jsonb_build_object('name_raw', 'Missing required name')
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
                        WHEN l.status_id IS NULL THEN
                            dt.errors || jsonb_build_object('status_code_raw', 'Status code could not be resolved and is required for this operation.')
                        ELSE
                            dt.errors - %2$L::TEXT[]
                    END,
            warnings = CASE
                                WHEN (l.operation = 'update' OR NULLIF(trim(l.name), '') IS NOT NULL) AND l.status_id IS NOT NULL THEN
                                    jsonb_strip_nulls(
                                     (dt.warnings - %3$L::TEXT[]) ||
                                     jsonb_build_object('sector_code_raw', CASE WHEN NOT %5$L::boolean AND NULLIF(l.sector_code, '') IS NOT NULL AND l.resolved_sector_id IS NULL THEN l.sector_code ELSE NULL END) ||
                                     jsonb_build_object('unit_size_code_raw', CASE WHEN NULLIF(l.unit_size_code, '') IS NOT NULL AND l.resolved_unit_size_id IS NULL THEN l.unit_size_code ELSE NULL END) ||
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
        v_job.definition_snapshot->'import_definition'->>'mode' = 'establishment_formal'  -- %5$L: the sector is its legal unit's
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

END;
