-- Migration 20261221190002: identifier mismatches and the identifier correction job (6xfw8b)
--
-- A failed job's identifier mismatches (public.import_job_identifier_mismatches) are downloaded as a file
-- and settled by an identifier_correction job, which changes or removes stored identifiers with a
-- note on each unit. Other imports keep never changing a stored identifier.
BEGIN;

CREATE OR REPLACE FUNCTION admin.validate_import_definition(p_definition_id integer)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_definition public.import_definition;
    v_error_messages TEXT[] := ARRAY[]::TEXT[];
    v_is_valid BOOLEAN := true;
    v_step_codes TEXT[];
    v_has_time_from_context_step BOOLEAN;
    v_has_time_from_source_step BOOLEAN;
    v_has_valid_from_mapping BOOLEAN := false;
    v_has_valid_to_mapping BOOLEAN := false;
    v_source_col_rec RECORD;
    v_mapping_rec RECORD;
    v_temp_text TEXT;
BEGIN
    SELECT * INTO v_definition FROM public.import_definition WHERE id = p_definition_id;
    IF NOT FOUND THEN
        RAISE DEBUG 'validate_import_definition: Definition ID % not found. Skipping validation.', p_definition_id;
        RETURN;
    END IF;

    -- 1. Time Validity Method Check. An identifier correction has no time: a unit's identifiers are not
    -- temporal (public.import_mode identifier_correction).
    IF v_definition.mode <> 'identifier_correction' AND NOT EXISTS (SELECT 1 FROM public.import_definition_step ids JOIN public.import_step s ON s.id = ids.step_id WHERE ids.definition_id = p_definition_id AND s.code = 'valid_time') THEN
        v_is_valid := false;
        v_error_messages := array_append(v_error_messages, 'All import definitions must include the "valid_time" step.');
    END IF;

    IF v_definition.mode = 'identifier_correction' THEN
        NULL;
    ELSIF v_definition.valid_time_from = 'source_columns' THEN
        SELECT EXISTS (
            SELECT 1 FROM public.import_mapping im
            JOIN public.import_data_column idc ON im.target_data_column_id = idc.id JOIN public.import_step s ON idc.step_id = s.id
            WHERE im.definition_id = p_definition_id AND s.code = 'valid_time' AND idc.column_name = 'valid_from_raw' AND im.source_column_id IS NOT NULL AND im.is_ignored = FALSE
        ) INTO v_has_valid_from_mapping;
        SELECT EXISTS (
            SELECT 1 FROM public.import_mapping im
            JOIN public.import_data_column idc ON im.target_data_column_id = idc.id JOIN public.import_step s ON idc.step_id = s.id
            WHERE im.definition_id = p_definition_id AND s.code = 'valid_time' AND idc.column_name = 'valid_to_raw' AND im.source_column_id IS NOT NULL AND im.is_ignored = FALSE
        ) INTO v_has_valid_to_mapping;

        IF NOT (v_has_valid_from_mapping AND v_has_valid_to_mapping) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'When valid_time_from="source_columns", mappings for both "valid_from_raw" and "valid_to_raw" from source columns are required.');
        END IF;

    ELSIF v_definition.valid_time_from = 'job_provided' THEN
        SELECT EXISTS (
            SELECT 1 FROM public.import_mapping im
            JOIN public.import_data_column idc ON im.target_data_column_id = idc.id JOIN public.import_step s ON idc.step_id = s.id
            WHERE im.definition_id = p_definition_id AND s.code = 'valid_time' AND idc.column_name = 'valid_from_raw' AND im.source_expression = 'default' AND im.is_ignored = FALSE
        ) INTO v_has_valid_from_mapping;
        SELECT EXISTS (
            SELECT 1 FROM public.import_mapping im
            JOIN public.import_data_column idc ON im.target_data_column_id = idc.id JOIN public.import_step s ON idc.step_id = s.id
            WHERE im.definition_id = p_definition_id AND s.code = 'valid_time' AND idc.column_name = 'valid_to_raw' AND im.source_expression = 'default' AND im.is_ignored = FALSE
        ) INTO v_has_valid_to_mapping;

        IF NOT (v_has_valid_from_mapping AND v_has_valid_to_mapping) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'When valid_time_from="job_provided", mappings for both "valid_from_raw" and "valid_to_raw" using source_expression="default" are required.');
        END IF;

    ELSE
      v_is_valid := false;
      v_error_messages := array_append(v_error_messages, 'valid_time_from is NULL or has an unhandled value.');
    END IF;

    -- 2. Mode-specific step checks
    SELECT array_agg(s.code) INTO v_step_codes
    FROM public.import_definition_step ids
    JOIN public.import_step s ON ids.step_id = s.id
    WHERE ids.definition_id = p_definition_id;
    v_step_codes := COALESCE(v_step_codes, ARRAY[]::TEXT[]);

    IF v_definition.mode = 'legal_unit' THEN
        IF NOT ('legal_unit' = ANY(v_step_codes)) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'Mode "legal_unit" requires the "legal_unit" step.');
        END IF;
        IF NOT ('enterprise_link_for_legal_unit' = ANY(v_step_codes)) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'Mode "legal_unit" requires the "enterprise_link_for_legal_unit" step.');
        END IF;
    ELSIF v_definition.mode = 'establishment_formal' THEN
        IF NOT ('establishment' = ANY(v_step_codes)) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'Mode "establishment_formal" requires the "establishment" step.');
        END IF;
        IF NOT ('link_establishment_to_legal_unit' = ANY(v_step_codes)) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'Mode "establishment_formal" requires the "link_establishment_to_legal_unit" step.');
        END IF;
    ELSIF v_definition.mode = 'establishment_informal' THEN
        IF NOT ('establishment' = ANY(v_step_codes)) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'Mode "establishment_informal" requires the "establishment" step.');
        END IF;
        IF NOT ('enterprise_link_for_establishment' = ANY(v_step_codes)) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'Mode "establishment_informal" requires the "enterprise_link_for_establishment" step.');
        END IF;
    ELSIF v_definition.mode = 'generic_unit' THEN
        RAISE DEBUG '[Validate Def ID %] Mode is generic_unit, skipping LU/ES specific step checks.', p_definition_id;
    ELSIF v_definition.mode = 'identifier_correction' THEN
        IF NOT ('identifier_correction' = ANY(v_step_codes)) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'Mode "identifier_correction" requires the "identifier_correction" step.');
        END IF;
    ELSIF v_definition.mode = 'legal_relationship' THEN
        IF NOT ('legal_relationship' = ANY(v_step_codes)) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'Mode "legal_relationship" requires the "legal_relationship" step.');
        END IF;
        RAISE DEBUG '[Validate Def ID %] Mode is legal_relationship.', p_definition_id;
    ELSE
        v_is_valid := false;
        v_error_messages := array_append(v_error_messages, format('Unknown or unhandled import mode: %L.', v_definition.mode));
    END IF;

    IF EXISTS (
        SELECT 1
        FROM (
            SELECT s.priority
            FROM public.import_definition_step ids
            JOIN public.import_step s ON s.id = ids.step_id
            WHERE ids.definition_id = p_definition_id
            GROUP BY s.priority
            HAVING COUNT(*) > 1
        ) dup
    ) THEN
        v_is_valid := false;
        v_error_messages := array_append(v_error_messages, 'import_step priorities must be unique per definition (duplicates found).');
    END IF;

    -- 3. Check for mandatory steps
    -- An identifier correction finds its units itself, by the values it replaces (identifier_correction step).
    IF v_definition.mode NOT IN ('legal_relationship', 'identifier_correction') THEN
        IF NOT ('external_idents' = ANY(v_step_codes)) THEN
            v_is_valid := false;
            v_error_messages := array_append(v_error_messages, 'The "external_idents" step is mandatory.');
        END IF;
    END IF;
    IF NOT ('edit_info' = ANY(v_step_codes)) THEN
        v_is_valid := false;
        v_error_messages := array_append(v_error_messages, 'The "edit_info" step is mandatory.');
    END IF;
    IF NOT ('metadata' = ANY(v_step_codes)) THEN
        v_is_valid := false;
        v_error_messages := array_append(v_error_messages, 'The "metadata" step is mandatory.');
    END IF;

    -- 4. Source Column and Mapping Consistency
    IF 'external_idents' = ANY(v_step_codes) THEN
        DECLARE
            v_has_mapped_external_ident BOOLEAN;
        BEGIN
            SELECT EXISTS (
                SELECT 1 FROM public.import_mapping im
                JOIN public.import_data_column idc ON im.target_data_column_id = idc.id
                JOIN public.import_step s ON idc.step_id = s.id
                WHERE im.definition_id = p_definition_id
                  AND s.code = 'external_idents'
                  AND idc.purpose = 'source_input'
                  AND im.is_ignored = FALSE
            ) INTO v_has_mapped_external_ident;

            IF NOT v_has_mapped_external_ident THEN
                v_is_valid := false;
                v_error_messages := array_append(v_error_messages, 'At least one external identifier column (e.g., tax_ident, stat_ident) must be mapped for the "external_idents" step.');
            END IF;
        END;
    END IF;

    -- An identifier correction writes no data source: identifiers carry none.
    IF v_definition.data_source_id IS NULL AND v_definition.mode <> 'identifier_correction' THEN
        DECLARE
            v_data_source_code_mapped BOOLEAN;
            v_data_source_code_data_column_exists BOOLEAN;
        BEGIN
            SELECT EXISTS (
                SELECT 1
                FROM public.import_definition_step ids
                JOIN public.import_data_column idc ON ids.step_id = idc.step_id
                WHERE ids.definition_id = p_definition_id
                  AND idc.column_name = 'data_source_code_raw'
                  AND idc.purpose = 'source_input'
            ) INTO v_data_source_code_data_column_exists;

            IF v_data_source_code_data_column_exists THEN
                SELECT EXISTS (
                    SELECT 1 FROM public.import_mapping im
                    JOIN public.import_data_column idc ON im.target_data_column_id = idc.id
                    WHERE im.definition_id = p_definition_id
                      AND idc.column_name = 'data_source_code_raw'
                      AND idc.purpose = 'source_input'
                      AND im.is_ignored = FALSE
                ) INTO v_data_source_code_mapped;

                IF NOT v_data_source_code_mapped THEN
                    v_is_valid := false;
                    v_error_messages := array_append(v_error_messages, 'If import_definition.data_source_id is NULL and a "data_source_code_raw" source_input data column is available for the definition''s steps, it must be mapped.');
                END IF;
            ELSE
                v_is_valid := false;
                v_error_messages := array_append(v_error_messages, 'If import_definition.data_source_id is NULL, a "data_source_code_raw" source_input data column must be available via one of the definition''s steps and mapped. None found.');
            END IF;
        END;
    END IF;

    -- Unused source columns — skip columns for disabled external ident types.
    -- When an ident type is disabled, the synchronization procedure still creates
    -- the source column but doesn't create a mapping. That's not an error.
    FOR v_source_col_rec IN
        SELECT isc.column_name
        FROM public.import_source_column isc
        WHERE isc.definition_id = p_definition_id
          AND NOT EXISTS (
            SELECT 1 FROM public.import_mapping im
            WHERE im.definition_id = p_definition_id AND im.source_column_id = isc.id
          )
          AND NOT EXISTS (
            SELECT 1 FROM public.external_ident_type eit
            WHERE eit.enabled = false
              AND (isc.column_name = eit.code OR isc.column_name LIKE '%\_' || eit.code)
          )
    LOOP
        v_is_valid := false;
        v_error_messages := array_append(v_error_messages, format('Unused import_source_column: "%s". It is defined but not used in any mapping.', v_source_col_rec.column_name));
    END LOOP;

    FOR v_mapping_rec IN
        SELECT im.id as mapping_id, idc.column_name as target_col_name, s.code as target_step_code
        FROM public.import_mapping im
        JOIN public.import_data_column idc ON im.target_data_column_id = idc.id
        JOIN public.import_step s ON idc.step_id = s.id
        WHERE im.definition_id = p_definition_id
          AND im.is_ignored = FALSE
          AND NOT EXISTS (
            SELECT 1 FROM public.import_definition_step ids
            WHERE ids.definition_id = p_definition_id AND ids.step_id = s.id
          )
    LOOP
        v_is_valid := false;
        v_error_messages := array_append(v_error_messages, format('Mapping ID %s targets data column "%s" in step "%s", but this step is not part of the definition.', v_mapping_rec.mapping_id, v_mapping_rec.target_col_name, v_mapping_rec.target_step_code));
    END LOOP;

    -- Final Update
    IF v_is_valid THEN
        UPDATE public.import_definition
        SET valid = true, validation_error = NULL
        WHERE id = p_definition_id;
    ELSE
        SELECT string_agg(DISTINCT error_msg, '; ') INTO v_temp_text FROM unnest(v_error_messages) AS error_msg;
        UPDATE public.import_definition
        SET valid = false, validation_error = v_temp_text
        WHERE id = p_definition_id;
    END IF;

END;
$function$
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
    v_inserting := v_job.strategy IN ('insert_only', 'insert_or_update');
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

    -- An identifier correction changes an identifier only where the file gives both the stored value
    -- and the new one: a pair <code>_existing and <code> (public.import_mode identifier_correction).
    IF v_job.definition_snapshot->'import_definition'->>'mode' = 'identifier_correction' AND NOT EXISTS (
        SELECT 1
          FROM public.external_ident_type_enabled AS eit
         WHERE eit.shape = 'regular'
           AND (eit.code || '_existing') = ANY (SELECT trim(c) FROM unnest(p_column_names) AS c)
           AND eit.code::text = ANY (SELECT trim(c) FROM unnest(p_column_names) AS c)
    ) THEN
        RAISE EXCEPTION 'This file cannot be imported with %: it needs a pair of columns for an identifier it changes, <code>_existing and <code>, e.g. % and %.',
                v_job.definition_snapshot->'import_definition'->>'name',
                (SELECT eit.code || '_existing' FROM public.external_ident_type_enabled AS eit WHERE eit.shape = 'regular' ORDER BY eit.priority LIMIT 1),
                (SELECT eit.code FROM public.external_ident_type_enabled AS eit WHERE eit.shape = 'regular' ORDER BY eit.priority LIMIT 1)
            USING ERRCODE = 'check_violation',
                  HINT = 'Download the Identifier mismatch file of the failed job: that file has the pairs.';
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

-- ============================================================================
-- The identifier mismatches of a failed job (6xfw8b)
-- ============================================================================

CREATE FUNCTION import.unit_name(unit_type public.statistical_unit_type, unit_id integer)
RETURNS text
LANGUAGE sql
STABLE
AS $unit_name$
    SELECT CASE unit_name.unit_type
        WHEN 'legal_unit' THEN (SELECT lu.name FROM public.legal_unit AS lu WHERE lu.id = unit_name.unit_id ORDER BY lu.valid_from DESC LIMIT 1)
        WHEN 'establishment' THEN (SELECT es.name FROM public.establishment AS es WHERE es.id = unit_name.unit_id ORDER BY es.valid_from DESC LIMIT 1)
        WHEN 'enterprise' THEN (SELECT en.short_name FROM public.enterprise AS en WHERE en.id = unit_name.unit_id)
        WHEN 'power_group' THEN (SELECT pg.name FROM public.power_group AS pg WHERE pg.id = unit_name.unit_id)
    END;
$unit_name$;

COMMENT ON FUNCTION import.unit_name(public.statistical_unit_type, integer) IS
'The name a person knows a unit by: its latest name (an enterprise its short name). For messages and files that name a unit by its identifiers.';

CREATE FUNCTION import.identifier_unit_type(ei public.external_ident)
RETURNS public.statistical_unit_type
LANGUAGE sql
IMMUTABLE
AS $identifier_unit_type$
    SELECT CASE WHEN ei.legal_unit_id IS NOT NULL THEN 'legal_unit'
                WHEN ei.establishment_id IS NOT NULL THEN 'establishment'
                WHEN ei.enterprise_id IS NOT NULL THEN 'enterprise'
                WHEN ei.power_group_id IS NOT NULL THEN 'power_group'
           END::public.statistical_unit_type;
$identifier_unit_type$;

COMMENT ON FUNCTION import.identifier_unit_type(public.external_ident) IS
'The type of unit an identifier belongs to, from which of its unit columns is set. NULL for a person''s identifier: a person is not a statistical unit.';

CREATE FUNCTION import.identifier_unit_id(ei public.external_ident)
RETURNS integer
LANGUAGE sql
IMMUTABLE
AS $identifier_unit_id$
    SELECT COALESCE(ei.legal_unit_id, ei.establishment_id, ei.enterprise_id, ei.power_group_id);
$identifier_unit_id$;

COMMENT ON FUNCTION import.identifier_unit_id(public.external_ident) IS
'The id of the unit an identifier belongs to, of the type import.identifier_unit_type gives.';

CREATE FUNCTION import.job_identifier_findings(p_job_id integer)
RETURNS TABLE (row_id integer, code text, type_id integer, type_priority integer, value text,
               held_by_type public.statistical_unit_type, held_by_id integer)
LANGUAGE plpgsql
STABLE
AS $job_identifier_findings$
DECLARE
    v_job public.import_job;
    v_given text;
BEGIN
    SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = p_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_job_id;
    END IF;
    IF v_job.data_table_name IS NULL OR to_regclass(format('public.%I', v_job.data_table_name)) IS NULL
       OR v_job.definition_snapshot->'import_definition'->>'mode' = 'identifier_correction' THEN
        RETURN;
    END IF;

    -- Each regular identifier a failed row gives: one SELECT per type whose column the data table has.
    SELECT string_agg(format($$
        SELECT dt.row_id, %1$L::text AS code, %2$s::integer AS type_id, %3$s::integer AS type_priority,
               dt.%4$I::text AS value
          FROM public.%5$I AS dt
         WHERE dt.state = 'error' AND NULLIF(dt.%4$I, '') IS NOT NULL$$,
            eit.code /* %1$L */, eit.id /* %2$s */, eit.priority /* %3$s */,
            eit.code || '_raw' /* %4$I */, v_job.data_table_name /* %5$I */), ' UNION ALL ')
      INTO v_given
      FROM public.external_ident_type_enabled AS eit
     WHERE eit.shape = 'regular'
       AND EXISTS (SELECT 1 FROM pg_catalog.pg_attribute AS a
                    WHERE a.attrelid = format('public.%I', v_job.data_table_name)::regclass
                      AND a.attname = eit.code || '_raw' AND a.attnum > 0 AND NOT a.attisdropped);
    IF v_given IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY EXECUTE format($$
        SELECT g.row_id, g.code, g.type_id, g.type_priority, g.value,
               import.identifier_unit_type(ei), import.identifier_unit_id(ei)
          FROM (%1$s) AS g
          LEFT JOIN public.external_ident AS ei
                 ON ei.type_id = g.type_id AND ei.ident = g.value AND ei.shape = 'regular'
    $$, v_given /* %1$s */);
END;
$job_identifier_findings$;

COMMENT ON FUNCTION import.job_identifier_findings(integer) IS
'Each regular identifier a failed row of a job gives, and the unit that holds that value now (held_by_type, held_by_id; empty when none does). The building block of a failed job''s identifier problems, sorted the way its error messages name them: public.import_job_identifier_mismatches and public.import_job_identifier_conflicts. Read from the stored identifiers now, so a problem that is corrected is gone. An identifier_correction job has none.';

CREATE FUNCTION public.import_job_identifier_mismatches(p_job_id integer)
RETURNS TABLE (row_id integer, unit_type public.statistical_unit_type, unit_id integer, name text,
               identifiers jsonb, mismatches jsonb)
LANGUAGE sql
STABLE
AS $import_job_identifier_mismatches$
    WITH finding AS (
        SELECT * FROM import.job_identifier_findings(p_job_id)
    ),
    -- The one unit the row's identifiers find. A row whose identifiers find two units is an
    -- Identifier conflict (public.import_job_identifier_conflicts), not a mismatch.
    found AS (
        SELECT f.row_id, min(f.held_by_type::text)::public.statistical_unit_type AS unit_type, min(f.held_by_id) AS unit_id
          FROM finding AS f
         WHERE f.held_by_id IS NOT NULL
         GROUP BY f.row_id
        HAVING count(DISTINCT (f.held_by_type, f.held_by_id)) = 1
    ),
    judged AS (
        SELECT f.row_id, f.code, f.value, u.unit_type, u.unit_id, stored.ident::text AS stored,
               -- A mismatch: a value that finds no unit, where the unit has another value of the type.
               f.held_by_id IS NULL AND stored.ident IS NOT NULL AND stored.ident::text <> f.value AS mismatch
          FROM finding AS f
          JOIN found AS u ON u.row_id = f.row_id
          LEFT JOIN public.external_ident AS stored
                 ON stored.type_id = f.type_id AND stored.shape = 'regular'
                AND import.identifier_unit_type(stored) = u.unit_type
                AND import.identifier_unit_id(stored) = u.unit_id
    )
    SELECT j.row_id, j.unit_type, j.unit_id, import.unit_name(j.unit_type, j.unit_id),
           COALESCE(jsonb_object_agg(j.code, j.value) FILTER (WHERE NOT j.mismatch), '{}'::jsonb),
           jsonb_object_agg(j.code, jsonb_build_object('existing', j.stored, 'upload', j.value)) FILTER (WHERE j.mismatch)
      FROM judged AS j
     GROUP BY j.row_id, j.unit_type, j.unit_id
    HAVING bool_or(j.mismatch)
     ORDER BY j.row_id;
$import_job_identifier_mismatches$;

COMMENT ON FUNCTION public.import_job_identifier_mismatches(integer) IS
'The failed rows of a job with an Identifier mismatch (the kind its error message leads with), one line each: the row''s identifiers find one unit, and give another identifier a value that differs from the one stored on that unit. The line has the unit, the identifiers that agree with it (identifiers: {code: value}) and those that differ (mismatches: {code: {existing, upload}}). Other imports never change a stored identifier, so such a row stays failed until an identifier_correction job (public.import_mode) says which value is right. Read from the stored identifiers now (import.job_identifier_findings), so a mismatch that is corrected is gone.';

CREATE FUNCTION public.import_job_identifier_conflicts(p_job_id integer)
RETURNS TABLE (row_id integer)
LANGUAGE sql
STABLE
AS $import_job_identifier_conflicts$
    SELECT f.row_id
      FROM import.job_identifier_findings(p_job_id) AS f
     WHERE f.held_by_id IS NOT NULL
     GROUP BY f.row_id
    HAVING count(DISTINCT (f.held_by_type, f.held_by_id)) > 1
     ORDER BY f.row_id;
$import_job_identifier_conflicts$;

COMMENT ON FUNCTION public.import_job_identifier_conflicts(integer) IS
'The failed rows of a job with an Identifier conflict (the kind its error message leads with): the row''s identifiers find different units, so it cannot say which unit it is about. Downloaded as they were uploaded, with their errors, apart from the other errors. Read from the stored identifiers now (import.job_identifier_findings): once the units are corrected, such a row may become a mismatch or no problem at all.';

CREATE FUNCTION public.import_job_identifier_mismatch_columns(p_job_id integer)
RETURNS text[]
LANGUAGE sql
STABLE
AS $import_job_identifier_mismatch_columns$
    WITH mismatch AS (
        SELECT m.identifiers, m.mismatches FROM public.import_job_identifier_mismatches(p_job_id) AS m
    ), code AS (
        SELECT DISTINCT k.code, eit.priority, true AS differs
          FROM mismatch, jsonb_object_keys(mismatch.mismatches) AS k(code)
          JOIN public.external_ident_type AS eit ON eit.code = k.code
        UNION
        SELECT DISTINCT k.code, eit.priority, false
          FROM mismatch, jsonb_object_keys(mismatch.identifiers) AS k(code)
          JOIN public.external_ident_type AS eit ON eit.code = k.code
    ), grouped AS (
        SELECT code.code, min(code.priority) AS priority, bool_or(code.differs) AS differs FROM code GROUP BY code.code
    )
    SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM mismatch) THEN ARRAY[]::text[] ELSE
           ARRAY['failed_row', 'unit_type', 'name']
           || COALESCE((SELECT array_agg(g.code ORDER BY g.priority) FROM grouped AS g WHERE NOT g.differs), ARRAY[]::text[])
           || COALESCE((SELECT array_agg(col ORDER BY g.priority, part)
                          FROM grouped AS g,
                               LATERAL (VALUES (1, g.code || '_existing'), (2, g.code || '_upload'), (3, g.code)) AS p(part, col)
                         WHERE g.differs), ARRAY[]::text[])
           || ARRAY['notes'] END;
$import_job_identifier_mismatch_columns$;

COMMENT ON FUNCTION public.import_job_identifier_mismatch_columns(integer) IS
'The header of a failed job''s identifier mismatch file, the file an identifier_correction job (public.import_mode) imports: failed_row (the row of the failed job), unit_type and name of the unit, then each identifier type that only agrees, then for each type that differs <code>_existing (the stored value), <code>_upload (the failed file''s value) and <code> (empty, for the right value: the person''s one decision), and notes (empty, for why). Only the types that differ in the job get the three columns. Empty when the job has no mismatch.';

CREATE FUNCTION public.import_job_identifier_mismatch_file(p_job_id integer)
RETURNS TABLE (row_id integer, line_no bigint, line jsonb)
LANGUAGE sql
STABLE
AS $import_job_identifier_mismatch_file$
    SELECT m.row_id, m.line_no,
           jsonb_build_object('failed_row', m.row_id::text, 'unit_type', m.unit_type::text, 'name', m.name, 'notes', NULL)
           -- An identifier that agrees goes in its own column; where its type differs in another row, that is
           -- the column for the right value, so the row is found by it and changes nothing of that type.
           || COALESCE((SELECT jsonb_object_agg(i.key, i.value) FROM jsonb_each_text(m.identifiers) AS i), '{}'::jsonb)
           || COALESCE((SELECT jsonb_object_agg(x.col, x.val)
                          FROM jsonb_each(m.mismatches) AS k,
                               LATERAL (VALUES (k.key || '_existing', k.value->>'existing'),
                                               (k.key || '_upload', k.value->>'upload'),
                                               -- The right value starts empty: a line left so is not decided.
                                               (k.key, NULL)) AS x(col, val)), '{}'::jsonb)
      FROM public.import_job_identifier_mismatches(p_job_id)
           WITH ORDINALITY AS m(row_id, unit_type, unit_id, name, identifiers, mismatches, line_no)
     ORDER BY m.line_no;
$import_job_identifier_mismatch_file$;

COMMENT ON FUNCTION public.import_job_identifier_mismatch_file(integer) IS
'The lines of a failed job''s identifier mismatch file, one per failed row of public.import_job_identifier_mismatches, numbered in that order (line_no), each a JSON object keyed by the columns of public.import_job_identifier_mismatch_columns (a column the line has no value for is absent or null). The download writes it as CSV or Excel.';

CREATE FUNCTION public.identifier_mismatch_count(job public.import_job)
RETURNS integer
LANGUAGE sql
STABLE
AS $identifier_mismatch_count$
    SELECT CASE WHEN job.state IN ('finished', 'failed', 'waiting_for_review', 'approved', 'rejected', 'processing_data', 'stopped')
                     AND job.error_count > 0
                THEN (SELECT count(*)::integer FROM public.import_job_identifier_mismatches(job.id))
                ELSE 0 END;
$identifier_mismatch_count$;

COMMENT ON FUNCTION public.identifier_mismatch_count(public.import_job) IS
'How many of a job''s failed rows have an Identifier mismatch (public.import_job_identifier_mismatches), read as job.identifier_mismatch_count: the Identifier mismatch download, settled by an identifier_correction job.';

CREATE FUNCTION public.identifier_conflict_count(job public.import_job)
RETURNS integer
LANGUAGE sql
STABLE
AS $identifier_conflict_count$
    SELECT CASE WHEN job.state IN ('finished', 'failed', 'waiting_for_review', 'approved', 'rejected', 'processing_data', 'stopped')
                     AND job.error_count > 0
                THEN (SELECT count(*)::integer FROM public.import_job_identifier_conflicts(job.id))
                ELSE 0 END;
$identifier_conflict_count$;

COMMENT ON FUNCTION public.identifier_conflict_count(public.import_job) IS
'How many of a job''s failed rows have an Identifier conflict (public.import_job_identifier_conflicts), read as job.identifier_conflict_count: the Identifier conflict download. The job''s Other errors are error_count minus these and its identifier mismatches.';

-- ============================================================================
-- The identifier_correction step and its definition (6xfw8b)
-- ============================================================================

CREATE PROCEDURE import.analyse_identifier_correction(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
LANGUAGE plpgsql
AS $analyse_identifier_correction$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_given text;
    v_clears boolean;
    v_new_errors integer;
BEGIN
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list')
     WHERE code = p_step_code;
    -- Empty clears (public.import_empty_cells upsert): an empty new value removes the identifier.
    v_clears := v_job.empty_cells = 'upsert';

    -- Each identifier a row gives: a stored value it replaces (<code>_existing) with its new value
    -- (<code>), or, without <code>_existing, a value that finds the unit.
    SELECT string_agg(format($$
        SELECT dt.row_id, %1$L::text AS code, %2$s::integer AS type_id, %3$s::integer AS type_priority,
               NULLIF(%4$s, '') AS existing, NULLIF(dt.%5$I, '') AS new_value
          FROM public.%6$I AS dt$$,
            eit.code /* %1$L */, eit.id /* %2$s */, eit.priority /* %3$s */,
            CASE WHEN ex.attname IS NOT NULL THEN format('dt.%I', ex.attname) ELSE 'NULL::text' END /* %4$s */,
            eit.code || '_raw' /* %5$I */, v_job.data_table_name /* %6$I */), ' UNION ALL ')
      INTO v_given
      FROM public.external_ident_type_enabled AS eit
      LEFT JOIN pg_catalog.pg_attribute AS ex
             ON ex.attrelid = format('public.%I', v_job.data_table_name)::regclass
            AND ex.attname = eit.code || '_existing_raw' AND ex.attnum > 0 AND NOT ex.attisdropped
     WHERE eit.shape = 'regular'
       AND EXISTS (SELECT 1 FROM public.import_job_column AS jc
                    WHERE jc.job_id = p_job_id AND jc.use = 'used'
                      AND jc.data_column IN (eit.code || '_raw', eit.code || '_existing_raw'));

    IF to_regclass('pg_temp.ic_given') IS NOT NULL THEN DROP TABLE ic_given; END IF;
    CREATE TEMP TABLE ic_given (row_id integer, code text, type_id integer, type_priority integer,
                                existing text, new_value text, held_by_type public.statistical_unit_type,
                                held_by_id integer, decided boolean NOT NULL DEFAULT false) ON COMMIT DROP;
    IF to_regclass('pg_temp.ic_error') IS NOT NULL THEN DROP TABLE ic_error; END IF;
    CREATE TEMP TABLE ic_error (row_id integer, key text, message text) ON COMMIT DROP;
    IF to_regclass('pg_temp.ic_row') IS NOT NULL THEN DROP TABLE ic_row; END IF;
    CREATE TEMP TABLE ic_row (row_id integer PRIMARY KEY, unit_type public.statistical_unit_type, unit_id integer,
                              unit_type_raw text, notes text, file_idents jsonb, failed_row text) ON COMMIT DROP;

    IF v_given IS NOT NULL THEN
        EXECUTE format($$
            INSERT INTO ic_given (row_id, code, type_id, type_priority, existing, new_value, held_by_type, held_by_id)
            SELECT g.row_id, g.code, g.type_id, g.type_priority, g.existing, g.new_value,
                   import.identifier_unit_type(ei), import.identifier_unit_id(ei)
              FROM (%1$s) AS g
              LEFT JOIN public.external_ident AS ei
                     ON ei.type_id = g.type_id AND ei.shape = 'regular'
                    AND ei.ident = COALESCE(g.existing, g.new_value)
             WHERE g.existing IS NOT NULL OR g.new_value IS NOT NULL$$, v_given);
    END IF;

    EXECUTE format($$
        INSERT INTO ic_row (row_id, unit_type_raw, notes, failed_row)
        SELECT dt.row_id, NULLIF(dt.unit_type_raw, ''), NULLIF(dt.notes_raw, ''), NULLIF(btrim(dt.failed_row_raw), '')
          FROM public.%1$I AS dt
    $$, v_job.data_table_name);
    -- The row's identifiers as the file gives them, for messages: <code>_existing and <code> columns by name.
    UPDATE ic_row AS r SET file_idents = f.idents
      FROM (SELECT g.row_id,
                   jsonb_object_agg(CASE WHEN x.is_existing THEN g.code || '_existing' ELSE g.code END, x.value
                                    ORDER BY g.type_priority, x.is_existing DESC) AS idents
              FROM ic_given AS g
              CROSS JOIN LATERAL (VALUES (true, g.existing), (false, g.new_value)) AS x(is_existing, value)
             WHERE x.value IS NOT NULL
             GROUP BY g.row_id) AS f
     WHERE r.row_id = f.row_id;

    -- A line of a mismatch file says which row of the failed job it is about: its right values go there.
    INSERT INTO ic_error (row_id, key, message)
    SELECT r.row_id, 'failed_row', format('Failed row not a number: %L is not a row of the failed job', r.failed_row)
      FROM ic_row AS r WHERE r.failed_row !~ '^[0-9]+$';

    -- A value that names no unit.
    INSERT INTO ic_error (row_id, key, message)
    SELECT g.row_id, CASE WHEN g.existing IS NOT NULL THEN g.code || '_existing' ELSE g.code END,
           format('Identifier not found: no unit has %s %L', g.code, COALESCE(g.existing, g.new_value))
      FROM ic_given AS g
     WHERE g.held_by_id IS NULL AND (g.existing IS NOT NULL OR g.new_value IS NOT NULL);
    -- A person's identifier: persons are not corrected here.
    INSERT INTO ic_error (row_id, key, message)
    SELECT g.row_id, g.code, format('Identifier of a person: %s %L belongs to a person; correct it on the person', g.code, COALESCE(g.existing, g.new_value))
      FROM ic_given AS g JOIN public.external_ident AS ei
        ON ei.type_id = g.type_id AND ei.ident = COALESCE(g.existing, g.new_value) AND ei.person_id IS NOT NULL;

    -- The unit: every value given names the same one, as in any import.
    UPDATE ic_row AS r SET unit_type = u.unit_type, unit_id = u.unit_id
      FROM (SELECT g.row_id, min(g.held_by_type::text)::public.statistical_unit_type AS unit_type, min(g.held_by_id) AS unit_id
              FROM ic_given AS g WHERE g.held_by_id IS NOT NULL
             GROUP BY g.row_id
            HAVING count(DISTINCT (g.held_by_type, g.held_by_id)) = 1) AS u
     WHERE r.row_id = u.row_id;
    INSERT INTO ic_error (row_id, key, message)
    SELECT g.row_id, CASE WHEN g.existing IS NOT NULL THEN g.code || '_existing' ELSE g.code END,
           format('Identifier conflict: the file''s identifiers %s find different units: ',
                  (SELECT r.file_idents FROM ic_row AS r WHERE r.row_id = g.row_id)) || (
               SELECT string_agg(format('by %s %L %s %L %s', CASE WHEN o.existing IS NOT NULL THEN o.code || '_existing' ELSE o.code END,
                                        COALESCE(o.existing, o.new_value), replace(o.held_by_type::text, '_', ' '),
                                        import.unit_name(o.held_by_type, o.held_by_id),
                                        public.get_external_idents(o.held_by_type, o.held_by_id)),
                                 '; ' ORDER BY (o.code = g.code) DESC, o.type_priority)
                 FROM ic_given AS o WHERE o.row_id = g.row_id AND o.held_by_id IS NOT NULL)
      FROM ic_given AS g
     WHERE g.held_by_id IS NOT NULL
       AND EXISTS (SELECT 1 FROM ic_given AS o WHERE o.row_id = g.row_id AND o.held_by_id IS NOT NULL
                      AND (o.held_by_type, o.held_by_id) IS DISTINCT FROM (g.held_by_type, g.held_by_id));

    -- What the row says the unit is must be what its identifiers name.
    INSERT INTO ic_error (row_id, key, message)
    SELECT r.row_id, 'unit_type',
           format('Unit type mismatch: the file''s identifiers %s find %s %L %s, but unit_type says %L', r.file_idents,
                  replace(r.unit_type::text, '_', ' '), import.unit_name(r.unit_type, r.unit_id),
                  public.get_external_idents(r.unit_type, r.unit_id), r.unit_type_raw)
      FROM ic_row AS r
     WHERE r.unit_id IS NOT NULL AND r.unit_type_raw IS NOT NULL AND r.unit_type_raw <> r.unit_type::text;

    -- The right value <code> of a pair <code>_existing and <code> is the line's one decision. Empty, it is
    -- not decided, and that identifier stays as it is, in the register and in the failed row; under
    -- Empty clears, empty is the decision that the unit has no such identifier.
    UPDATE ic_given AS g SET decided = g.new_value IS NOT NULL OR v_clears WHERE g.existing IS NOT NULL;
    -- A line without a failed row only changes the register: a right value that is the stored one does nothing.
    INSERT INTO ic_error (row_id, key, message)
    SELECT r.row_id, first.code,
           format('No identifier change: %1$s is still the stored %2$L; write the right %1$s', first.code, first.existing)
      FROM ic_row AS r
      JOIN LATERAL (SELECT g.code, g.existing FROM ic_given AS g
                     WHERE g.row_id = r.row_id AND g.decided
                     ORDER BY g.type_priority LIMIT 1) AS first ON true
     WHERE r.failed_row IS NULL
       AND NOT EXISTS (SELECT 1 FROM ic_given AS g WHERE g.row_id = r.row_id AND g.decided
                          AND g.new_value IS DISTINCT FROM g.existing);
    -- A changed identifier says why: the note is kept on the unit with the change.
    INSERT INTO ic_error (row_id, key, message)
    SELECT r.row_id, 'notes', 'Note missing: write why the identifier changes; the note is kept on the unit'
      FROM ic_row AS r
     WHERE r.notes IS NULL
       AND EXISTS (SELECT 1 FROM ic_given AS g WHERE g.row_id = r.row_id AND g.decided
                      AND g.new_value IS DISTINCT FROM g.existing);
    INSERT INTO ic_error (row_id, key, message)
    SELECT g.row_id, g.code, public.external_ident_value_error(eit, g.new_value)
      FROM ic_given AS g JOIN public.external_ident_type AS eit ON eit.id = g.type_id
     WHERE g.existing IS NOT NULL AND g.new_value IS NOT NULL AND g.new_value <> g.existing
       AND public.external_ident_value_error(eit, g.new_value) IS NOT NULL;
    -- A unit keeps at least one identifier: removing its last ones would leave nothing to find it by.
    INSERT INTO ic_error (row_id, key, message)
    SELECT r.row_id, (SELECT g.code FROM ic_given AS g WHERE g.row_id = r.row_id AND g.decided AND g.new_value IS NULL ORDER BY g.type_priority LIMIT 1),
           format('Last identifier: %s %L %s would have no identifier left; keep one', replace(r.unit_type::text, '_', ' '),
                  import.unit_name(r.unit_type, r.unit_id), public.get_external_idents(r.unit_type, r.unit_id))
      FROM ic_row AS r
     WHERE r.unit_id IS NOT NULL
       AND EXISTS (SELECT 1 FROM ic_given AS g WHERE g.row_id = r.row_id AND g.decided AND g.new_value IS NULL)
       AND NOT EXISTS (SELECT 1 FROM public.external_ident AS ei
                        WHERE import.identifier_unit_type(ei) = r.unit_type AND import.identifier_unit_id(ei) = r.unit_id
                          AND NOT EXISTS (SELECT 1 FROM ic_given AS g
                                           WHERE g.row_id = r.row_id AND g.type_id = ei.type_id
                                             AND g.decided AND g.new_value IS NULL));

    -- Across the rows that otherwise hold: one right value per identifier of a unit (rows about the same
    -- unit, as a failed file has for each of its periods, may give the same one), one unit per new value,
    -- and a new value another unit holds only where that unit gives it up in this job (a swap). A row
    -- that fails may break another's swap, so this repeats until no row fails anew.
    LOOP
        WITH ok AS (
            SELECT g.*, r.unit_type, r.unit_id FROM ic_given AS g JOIN ic_row AS r ON r.row_id = g.row_id
             WHERE g.decided AND g.new_value IS DISTINCT FROM g.existing
               AND r.unit_id IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM ic_error AS e WHERE e.row_id = g.row_id)
        ), failing AS (
            SELECT o.row_id, o.code,
                   format('Identifier changed twice: %s of %s %L %s is given different right values: rows %s', o.code,
                          replace(o.unit_type::text, '_', ' '), import.unit_name(o.unit_type, o.unit_id),
                          public.get_external_idents(o.unit_type, o.unit_id),
                          (SELECT string_agg(p.row_id::text, ', ' ORDER BY p.row_id) FROM ok AS p
                            WHERE p.type_id = o.type_id AND p.unit_type = o.unit_type AND p.unit_id = o.unit_id)) AS message
              FROM ok AS o
             WHERE EXISTS (SELECT 1 FROM ok AS p WHERE p.type_id = o.type_id AND p.unit_type = o.unit_type
                              AND p.unit_id = o.unit_id AND p.new_value IS DISTINCT FROM o.new_value)
            UNION ALL
            SELECT o.row_id, o.code,
                   format('New value given twice: %s %L is given to more than one unit: rows %s', o.code, o.new_value,
                          (SELECT string_agg(p.row_id::text, ', ' ORDER BY p.row_id) FROM ok AS p
                            WHERE p.type_id = o.type_id AND p.new_value = o.new_value))
              FROM ok AS o
             WHERE o.new_value IS NOT NULL
               AND EXISTS (SELECT 1 FROM ok AS p WHERE p.type_id = o.type_id AND p.new_value = o.new_value
                              AND (p.unit_type, p.unit_id) IS DISTINCT FROM (o.unit_type, o.unit_id))
            UNION ALL
            SELECT o.row_id, o.code,
                   format('Identifier taken: the file''s identifiers %s give %s %L, which belongs to %s %L %s; to move it, correct that unit in this file too',
                          (SELECT r.file_idents FROM ic_row AS r WHERE r.row_id = o.row_id),
                          o.code, o.new_value, replace(import.identifier_unit_type(ei)::text, '_', ' '),
                          import.unit_name(import.identifier_unit_type(ei), import.identifier_unit_id(ei)),
                          public.get_external_idents(import.identifier_unit_type(ei), import.identifier_unit_id(ei)))
              FROM ok AS o
              JOIN public.external_ident AS ei ON ei.type_id = o.type_id AND ei.ident = o.new_value AND ei.shape = 'regular'
             WHERE (import.identifier_unit_type(ei), import.identifier_unit_id(ei)) IS DISTINCT FROM (o.unit_type, o.unit_id)
               AND NOT EXISTS (SELECT 1 FROM ok AS p
                                WHERE p.type_id = o.type_id AND p.existing = o.new_value
                                  AND p.unit_type = import.identifier_unit_type(ei) AND p.unit_id = import.identifier_unit_id(ei))
        )
        INSERT INTO ic_error (row_id, key, message)
        SELECT DISTINCT ON (f.row_id, f.code) f.row_id, f.code, f.message FROM failing AS f ORDER BY f.row_id, f.code, f.message;
        GET DIAGNOSTICS v_new_errors = ROW_COUNT;
        EXIT WHEN v_new_errors = 0;
    END LOOP;

    EXECUTE format($$
        UPDATE public.%1$I AS dt SET
            unit_type = r.unit_type::text,
            unit_id = r.unit_id,
            -- Each right value decided: the register takes those that differ from the stored value
            -- (import.process_identifier_correction), the failed row all of them (public.import_job_apply_identifier_corrections).
            changes = (SELECT jsonb_agg(jsonb_build_object('code', g.code, 'type_id', g.type_id,
                                                           'existing', g.existing, 'new', g.new_value)
                                        ORDER BY g.type_priority)
                         FROM ic_given AS g WHERE g.row_id = dt.row_id AND g.decided),
            operation = 'update',
            -- A line with no right value written is not decided: it changes nothing, and says so.
            action = CASE WHEN e.errors IS NULL AND d.row_id IS NOT NULL THEN 'use' ELSE 'skip' END::public.import_row_action_type,
            warnings = CASE WHEN e.errors IS NULL AND d.row_id IS NULL
                            THEN COALESCE(dt.warnings, '{}'::jsonb) || jsonb_build_object(COALESCE(
                                     (SELECT g.code FROM ic_given AS g WHERE g.row_id = dt.row_id AND g.existing IS NOT NULL
                                       ORDER BY g.type_priority LIMIT 1), 'failed_row'),
                                     'Not decided: no right value is written, so this line changes nothing')
                            ELSE dt.warnings END,
            errors = COALESCE(dt.errors, '{}'::jsonb) || COALESCE(e.errors, '{}'::jsonb),
            state = CASE WHEN e.errors IS NULL THEN dt.state ELSE 'error' END::public.import_data_state,
            last_completed_priority = %2$L
          FROM ic_row AS r
          LEFT JOIN (SELECT e.row_id, jsonb_object_agg(e.key, e.message) AS errors
                       FROM (SELECT DISTINCT ON (row_id, key) row_id, key, message FROM ic_error ORDER BY row_id, key, message) AS e
                      GROUP BY e.row_id) AS e ON e.row_id = r.row_id
          LEFT JOIN (SELECT DISTINCT g.row_id FROM ic_given AS g WHERE g.decided) AS d ON d.row_id = r.row_id
         WHERE dt.row_id = r.row_id
    $$, v_job.data_table_name /* %1$I */, v_step.priority /* %2$L */);
END;
$analyse_identifier_correction$;

COMMENT ON PROCEDURE import.analyse_identifier_correction(integer, integer, text) IS
'Analyses an identifier_correction job (public.import_mode) as a whole, as it may swap values between rows. Each row names its unit by every identifier it gives (each <code>_existing, and each <code> without one), all of which must name the same unit, of the row''s unit_type when given. For each pair <code>_existing and <code>, the right value <code> is the row''s decision: a right value that differs from the stored one changes the stored identifier, and the row then needs notes; under Empty clears an empty <code> removes it (the unit keeps one); otherwise an empty <code> is not decided and changes nothing. A row from a mismatch file says in failed_row which row of the failed job it is about: its right values go to a copy of that job (public.import_job_apply_identifier_corrections), whether or not they change the register. Across rows: one right value per identifier of a unit, one unit per new value, and a value another unit holds only where that unit gives it up in the same job. A failing row gets its errors and action skip; a row with no right value gets a warning (Not decided) and action skip; a row that holds gets action use and its right values ([{code, type_id, existing, new}]).';

CREATE FUNCTION public.identifier_change_text(code text, old_value text, new_value text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $identifier_change_text$
    SELECT CASE
        WHEN identifier_change_text.old_value IS NULL
            THEN format('%s %s added', identifier_change_text.code, identifier_change_text.new_value)
        WHEN identifier_change_text.new_value IS NULL
            THEN format('%s %s removed', identifier_change_text.code, identifier_change_text.old_value)
        ELSE format('%s %s → %s', identifier_change_text.code, identifier_change_text.old_value, identifier_change_text.new_value)
    END;
$identifier_change_text$;

COMMENT ON FUNCTION public.identifier_change_text(text, text, text) IS
'How a unit''s notes (public.unit_notes) record a change of one of its identifiers: "tax_ident 1 → 2", "tax_ident 1 removed" or "tax_ident 2 added". The notes are the history of a unit''s identifiers; every way of changing one (the identifier correction job, public.external_ident_correct) writes this text.';

CREATE PROCEDURE import.process_identifier_correction(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
LANGUAGE plpgsql
AS $process_identifier_correction$
DECLARE
    v_job public.import_job;
BEGIN
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;

    -- Each stored identifier a row changes: its right value differs from the stored one. Rows about the same
    -- unit may give it the same right value (analysis lets nothing else through): it changes once.
    IF to_regclass('pg_temp.ic_change') IS NOT NULL THEN DROP TABLE ic_change; END IF;
    EXECUTE format($$
        CREATE TEMP TABLE ic_change ON COMMIT DROP AS
        SELECT dt.row_id, dt.unit_type::public.statistical_unit_type AS unit_type, dt.unit_id, dt.notes_raw AS notes,
               dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
               c.value->>'code' AS code, (c.value->>'type_id')::integer AS type_id, c.value->>'existing' AS existing,
               c.value->>'new' AS new_value, c.ordinality
          FROM public.%1$I AS dt,
               jsonb_array_elements(dt.changes) WITH ORDINALITY AS c(value, ordinality)
         WHERE dt.action = 'use' AND (c.value->>'new') IS DISTINCT FROM (c.value->>'existing')
    $$, v_job.data_table_name);

    -- First every replaced value goes, then the new ones come: a value two units swap is free when it is written.
    DELETE FROM public.external_ident AS ei
     USING ic_change AS c
     WHERE ei.type_id = c.type_id AND ei.shape = 'regular' AND ei.ident = c.existing
       AND import.identifier_unit_type(ei) = c.unit_type AND import.identifier_unit_id(ei) = c.unit_id;

    INSERT INTO public.external_ident (type_id, shape, ident, legal_unit_id, establishment_id, enterprise_id, power_group_id,
                                       edit_by_user_id, edit_at, edit_comment)
    SELECT DISTINCT ON (c.unit_type, c.unit_id, c.type_id) c.type_id, 'regular', c.new_value,
           CASE WHEN c.unit_type = 'legal_unit' THEN c.unit_id END,
           CASE WHEN c.unit_type = 'establishment' THEN c.unit_id END,
           CASE WHEN c.unit_type = 'enterprise' THEN c.unit_id END,
           CASE WHEN c.unit_type = 'power_group' THEN c.unit_id END,
           c.edit_by_user_id, c.edit_at, c.edit_comment
      FROM ic_change AS c
     WHERE c.new_value IS NOT NULL
     ORDER BY c.unit_type, c.unit_id, c.type_id, c.row_id;

    -- Each unit's notes keep what they say and add what changed and why, once per different line.
    MERGE INTO public.unit_notes AS un
    USING (
        SELECT n.unit_type, n.unit_id, string_agg(n.line, E'\n\n' ORDER BY n.row_id) AS lines,
               (array_agg(n.edit_by_user_id ORDER BY n.row_id DESC))[1] AS edit_by_user_id,
               max(n.edit_at) AS edit_at, (array_agg(n.edit_comment ORDER BY n.row_id DESC))[1] AS edit_comment
          FROM (SELECT DISTINCT ON (l.unit_type, l.unit_id, l.line) l.*
                  FROM (SELECT c.row_id, c.unit_type, c.unit_id, c.edit_by_user_id, c.edit_at, c.edit_comment,
                               string_agg(public.identifier_change_text(c.code, c.existing, c.new_value),
                                          ', ' ORDER BY c.ordinality) || ': ' || min(c.notes) AS line
                          FROM ic_change AS c
                         GROUP BY c.row_id, c.unit_type, c.unit_id, c.edit_by_user_id, c.edit_at, c.edit_comment) AS l
                 ORDER BY l.unit_type, l.unit_id, l.line, l.row_id) AS n
         GROUP BY n.unit_type, n.unit_id
    ) AS s
    ON COALESCE(un.legal_unit_id, -1) = CASE WHEN s.unit_type = 'legal_unit' THEN s.unit_id ELSE -1 END
       AND COALESCE(un.establishment_id, -1) = CASE WHEN s.unit_type = 'establishment' THEN s.unit_id ELSE -1 END
       AND COALESCE(un.enterprise_id, -1) = CASE WHEN s.unit_type = 'enterprise' THEN s.unit_id ELSE -1 END
       AND COALESCE(un.power_group_id, -1) = CASE WHEN s.unit_type = 'power_group' THEN s.unit_id ELSE -1 END
    WHEN MATCHED THEN
        UPDATE SET notes = un.notes || E'\n\n' || s.lines, edit_by_user_id = s.edit_by_user_id,
                   edit_at = s.edit_at, edit_comment = s.edit_comment
    WHEN NOT MATCHED THEN
        INSERT (notes, legal_unit_id, establishment_id, enterprise_id, power_group_id, edit_by_user_id, edit_at, edit_comment)
        VALUES (s.lines,
                CASE WHEN s.unit_type = 'legal_unit' THEN s.unit_id END,
                CASE WHEN s.unit_type = 'establishment' THEN s.unit_id END,
                CASE WHEN s.unit_type = 'enterprise' THEN s.unit_id END,
                CASE WHEN s.unit_type = 'power_group' THEN s.unit_id END,
                s.edit_by_user_id, s.edit_at, s.edit_comment);
END;
$process_identifier_correction$;

COMMENT ON PROCEDURE import.process_identifier_correction(integer, integer, text) IS
'Writes an identifier_correction job (public.import_mode) as a whole: removes each stored identifier that a row with action use gives another right value, then adds each new value, so two units can swap values in one job; and adds to each unit''s notes (public.unit_notes), per row, "<code> <old> → <new>" or "<code> <old> removed", then the row''s note. Rows about the same unit with the same right value change it once. Right values equal to the stored ones change nothing here: they go to the failed row only. The notes are the history of a unit''s identifiers: old values are not kept elsewhere.';

INSERT INTO public.import_step (code, name, priority, analyse_procedure, process_procedure, is_holistic, runs, runs_reason)
VALUES ('identifier_correction', 'Identifier correction', 15,
        'import.analyse_identifier_correction'::regproc, 'import.process_identifier_correction'::regproc, true,
        'always', 'Every row changes identifiers of a unit');

-- The step's fixed columns. Its columns per identifier type come from import.generate_identifier_correction_data_columns.
INSERT INTO public.import_data_column (step_id, column_name, column_type, purpose, is_nullable, priority)
SELECT s.id, c.column_name, c.column_type, c.purpose::public.import_data_column_purpose, true, c.priority
  FROM public.import_step AS s,
       (VALUES ('failed_row_raw', 'TEXT', 'source_input', 1),
               ('unit_type_raw', 'TEXT', 'source_input', 2),
               ('name_raw', 'TEXT', 'source_input', 3),
               ('notes_raw', 'TEXT', 'source_input', 4),
               ('unit_type', 'TEXT', 'internal', 5),
               ('unit_id', 'INTEGER', 'internal', 6),
               ('changes', 'JSONB', 'internal', 7),
               ('operation', 'public.import_row_operation_type', 'internal', 8),
               ('action', 'public.import_row_action_type', 'internal', 9),
               ('valid_from', 'DATE', 'internal', 10),
               ('valid_until', 'DATE', 'internal', 11)) AS c(column_name, column_type, purpose, priority)
 WHERE s.code = 'identifier_correction';

CREATE PROCEDURE import.generate_identifier_correction_data_columns()
LANGUAGE plpgsql
AS $generate_identifier_correction_data_columns$
DECLARE
    v_step_id integer;
    v_definition public.import_definition;
BEGIN
    SELECT id INTO STRICT v_step_id FROM public.import_step WHERE code = 'identifier_correction';

    -- Per regular identifier type: the new value (<code>), the stored value it replaces (<code>_existing)
    -- and the failed file's value (<code>_upload, to read). Priority from the type's own, after the fixed columns.
    INSERT INTO public.import_data_column (step_id, column_name, column_type, purpose, is_nullable, priority, target_pg_type)
    SELECT v_step_id, eit.code || p.suffix || '_raw', 'TEXT', 'source_input', true, 100 + eit.priority * 3 + p.part, 'character varying(50)'
      FROM public.external_ident_type_enabled AS eit,
           (VALUES (0, '_existing'), (1, '_upload'), (2, '')) AS p(part, suffix)
     WHERE eit.shape = 'regular'
    ON CONFLICT (step_id, column_name) DO UPDATE SET priority = EXCLUDED.priority
     WHERE public.import_data_column.priority IS DISTINCT FROM EXCLUDED.priority;

    -- The definition reads each of them from the file column of the same name. name and <code>_upload
    -- are there for the person: the job ignores them.
    SELECT * INTO v_definition FROM public.import_definition WHERE slug = 'identifier_correction';
    IF NOT FOUND OR NOT v_definition.enabled OR v_definition.custom THEN
        RETURN;
    END IF;
    INSERT INTO public.import_source_column (definition_id, column_name, priority)
    SELECT v_definition.id, regexp_replace(dc.column_name, '_raw$', ''), dc.priority
      FROM public.import_data_column AS dc
     WHERE dc.step_id = v_step_id AND dc.purpose = 'source_input'
    ON CONFLICT (definition_id, column_name) DO UPDATE SET priority = EXCLUDED.priority
     WHERE public.import_source_column.priority IS DISTINCT FROM EXCLUDED.priority;
    INSERT INTO public.import_mapping (definition_id, source_column_id, target_data_column_id, target_data_column_purpose, is_ignored)
    SELECT v_definition.id, sc.id, dc.id, 'source_input', false
      FROM public.import_data_column AS dc
      JOIN public.import_source_column AS sc
        ON sc.definition_id = v_definition.id AND sc.column_name = regexp_replace(dc.column_name, '_raw$', '')
     WHERE dc.step_id = v_step_id AND dc.purpose = 'source_input'
       AND NOT (dc.column_name = 'name_raw' OR dc.column_name LIKE '%\_upload\_raw')
    ON CONFLICT (definition_id, source_column_id, target_data_column_id) DO NOTHING;
    INSERT INTO public.import_mapping (definition_id, source_column_id, is_ignored)
    SELECT v_definition.id, sc.id, true
      FROM public.import_data_column AS dc
      JOIN public.import_source_column AS sc
        ON sc.definition_id = v_definition.id AND sc.column_name = regexp_replace(dc.column_name, '_raw$', '')
     WHERE dc.step_id = v_step_id AND dc.purpose = 'source_input'
       AND (dc.column_name = 'name_raw' OR dc.column_name LIKE '%\_upload\_raw')
       AND NOT EXISTS (SELECT 1 FROM public.import_mapping AS m WHERE m.definition_id = v_definition.id AND m.source_column_id = sc.id);
    PERFORM admin.validate_import_definition(v_definition.id);
END;
$generate_identifier_correction_data_columns$;

COMMENT ON PROCEDURE import.generate_identifier_correction_data_columns() IS
'Keeps the identifier_correction step''s columns per regular identifier type (<code>, <code>_existing, <code>_upload) and the identifier_correction definition''s file columns in step with the enabled identifier types (a lifecycle callback on public.external_ident_type). Ignored file columns (name, <code>_upload) also have a data column, so the definition''s source columns are never orphans (import.cleanup_orphaned_synced_mappings); they stay empty in a job.';

CREATE PROCEDURE import.cleanup_identifier_correction_data_columns()
LANGUAGE plpgsql
AS $cleanup_identifier_correction_data_columns$
BEGIN
    DELETE FROM public.import_data_column AS dc
     USING public.import_step AS s
     WHERE s.id = dc.step_id AND s.code = 'identifier_correction'
       AND dc.purpose = 'source_input'
       AND dc.column_name NOT IN ('failed_row_raw', 'unit_type_raw', 'name_raw', 'notes_raw')
       AND NOT EXISTS (SELECT 1 FROM public.external_ident_type_enabled AS eit
                        WHERE eit.shape = 'regular'
                          AND dc.column_name IN (eit.code || '_raw', eit.code || '_existing_raw', eit.code || '_upload_raw'));
END;
$cleanup_identifier_correction_data_columns$;

COMMENT ON PROCEDURE import.cleanup_identifier_correction_data_columns() IS
'Removes the identifier_correction step''s columns of identifier types no longer enabled; the definition''s file columns for them go with import.cleanup_orphaned_synced_mappings.';

INSERT INTO public.import_definition (slug, name, note, strategy, mode, valid_time_from, valid, custom, unique_units, empty_cells)
VALUES ('identifier_correction', 'Identifier correction',
        'Changes or removes stored identifiers of units that exist, with a note why on each unit. Its file is the identifier mismatch file of a failed job, with the right values and notes written in.',
        'update_only', 'identifier_correction', 'source_columns', false, false, false, 'patch');

SELECT import.link_steps_to_definition(
    (SELECT id FROM public.import_definition WHERE slug = 'identifier_correction'),
    ARRAY['identifier_correction', 'edit_info', 'metadata']);

CALL lifecycle_callbacks.add(
    'import_identifier_correction_data_columns',
    ARRAY['public.external_ident_type']::regclass[],
    'import.generate_identifier_correction_data_columns',
    'import.cleanup_identifier_correction_data_columns'
);
CALL import.generate_identifier_correction_data_columns();

DO $validate$
BEGIN
    IF NOT (SELECT valid FROM public.import_definition WHERE slug = 'identifier_correction') THEN
        RAISE EXCEPTION 'Definition identifier_correction is invalid: %',
            (SELECT validation_error FROM public.import_definition WHERE slug = 'identifier_correction');
    END IF;
END;
$validate$;

END;
