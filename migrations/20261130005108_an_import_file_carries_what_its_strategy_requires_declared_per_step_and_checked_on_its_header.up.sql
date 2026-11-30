-- Migration 20261130005108: an import file carries what its strategy requires, declared per step and
-- checked on its header (dbmsxy rule 3). Each data column states what a file must carry of its step
-- (import_data_column.file_requires); the job checks its header (import_job.upload_columns) against
-- its definition snapshot when it states it, before any row is read.
BEGIN;

CREATE TYPE public.import_file_requires AS ENUM ('nothing', 'one_of_step', 'one_of_step_when_inserting');
COMMENT ON TYPE public.import_file_requires IS
'What a file must carry of an import step, declared on the step''s columns (import_data_column.file_requires). nothing: the column may be absent. one_of_step: every file carries at least one of the step''s columns so marked (the identifier columns, by which each row names its unit). one_of_step_when_inserting: a file whose definition may create units (strategy insert_only, insert_or_update, insert_or_replace) carries at least one of them, since a new unit gets it no other way (its name; an establishment''s legal unit). Status and dates are never required of a file: status is derived, dates come from the job or the definition''s valid-time columns.';

ALTER TABLE public.import_data_column
    ADD COLUMN file_requires public.import_file_requires NOT NULL DEFAULT 'nothing',
    ADD CONSTRAINT file_requires_only_for_source_input
        CHECK (file_requires = 'nothing' OR purpose = 'source_input');
COMMENT ON COLUMN public.import_data_column.file_requires IS
'What a file must carry of this column''s step; see the type public.import_file_requires. Checked on the job''s header by admin.import_job_check_file_requires.';

-- The identifier columns name each row's unit; generated per external_ident_type
-- (import.generate_external_ident_data_columns, also for hierarchical types).
UPDATE public.import_data_column AS dc SET file_requires = 'one_of_step'
  FROM public.import_step AS s
 WHERE s.id = dc.step_id AND s.code = 'external_idents'
   AND dc.purpose = 'source_input' AND dc.is_uniquely_identifying;
-- A new unit's name, for legal units and establishments.
UPDATE public.import_data_column AS dc SET file_requires = 'one_of_step_when_inserting'
  FROM public.import_step AS s
 WHERE s.id = dc.step_id AND s.code IN ('legal_unit', 'establishment')
   AND dc.purpose = 'source_input' AND dc.column_name = 'name_raw';
-- A new establishment's legal unit; generated per external_ident_type (import.generate_link_lu_data_columns).
UPDATE public.import_data_column AS dc SET file_requires = 'one_of_step_when_inserting'
  FROM public.import_step AS s
 WHERE s.id = dc.step_id AND s.code = 'link_establishment_to_legal_unit'
   AND dc.purpose = 'source_input';

CREATE FUNCTION admin.import_job_check_file_requires()
RETURNS trigger
LANGUAGE plpgsql
AS $import_job_check_file_requires$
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
$import_job_check_file_requires$;
COMMENT ON FUNCTION admin.import_job_check_file_requires() IS
'Refuses a header (import_job.upload_columns) without what the definition''s strategy requires of a file, per step (import_data_column.file_requires, read from the definition snapshot): it names the missing columns and the way out. Runs before any row is read, so an upload fails at once rather than row by row.';

-- Its name sorts after import_job_derive_trigger, so on INSERT it reads the snapshot that trigger
-- sets (BEFORE triggers fire in name order).
CREATE TRIGGER import_job_validate_file_requires
    BEFORE INSERT OR UPDATE OF upload_columns ON public.import_job
    FOR EACH ROW EXECUTE FUNCTION admin.import_job_check_file_requires();

CREATE OR REPLACE PROCEDURE import.generate_external_ident_data_columns()
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_step_id INT;
    v_ident_type RECORD;
    v_base_priority INT;
    v_active_codes TEXT[];
    v_calculated_priority INT;
    v_slot_base INT;
    v_label TEXT;
    v_label_index INT;
    v_num_labels INT;
    v_labels_array TEXT[];
BEGIN
    SELECT id INTO v_step_id FROM public.import_step WHERE code = 'external_idents';
    IF v_step_id IS NULL THEN
        RAISE EXCEPTION 'external_idents step not found, cannot generate data columns.';
        RETURN;
    END IF;

    SELECT array_agg(code ORDER BY priority) INTO v_active_codes FROM public.external_ident_type_enabled;
    RAISE DEBUG '[import.generate_external_ident_data_columns] For step_id % (external_idents), ensuring data columns for active codes: %', v_step_id, v_active_codes;

    -- Get the highest priority among non-dynamic columns (those without purpose='source_input' and 'internal')
    SELECT COALESCE(MAX(idc.priority), 0) INTO v_base_priority
    FROM public.import_data_column idc
    WHERE idc.step_id = v_step_id
      AND idc.purpose NOT IN ('source_input', 'internal');

    FOR v_ident_type IN
        SELECT code, priority, shape, labels
        FROM public.external_ident_type_enabled
        ORDER BY priority
    LOOP
        IF v_ident_type.shape = 'regular' THEN
            -- Regular: source_input maps to external_ident.ident (varchar(50))
            v_calculated_priority := v_base_priority + 2 + v_ident_type.priority;

            -- dbmsxy: every file names its units with at least one identifier column (file_requires).
            INSERT INTO public.import_data_column (step_id, column_name, column_type, purpose, is_nullable, is_uniquely_identifying, priority, target_pg_type, file_requires)
            VALUES (v_step_id, v_ident_type.code || '_raw', 'TEXT', 'source_input', true, true, v_calculated_priority, 'character varying(50)', 'one_of_step')
            ON CONFLICT (step_id, column_name) DO UPDATE SET
                priority = EXCLUDED.priority,
                is_uniquely_identifying = EXCLUDED.is_uniquely_identifying,
                column_type = EXCLUDED.column_type,
                purpose = EXCLUDED.purpose,
                target_pg_type = EXCLUDED.target_pg_type,
                file_requires = EXCLUDED.file_requires
            WHERE public.import_data_column.priority != EXCLUDED.priority
               OR public.import_data_column.column_type != EXCLUDED.column_type
               OR public.import_data_column.purpose != EXCLUDED.purpose
               OR public.import_data_column.target_pg_type IS DISTINCT FROM EXCLUDED.target_pg_type
               OR public.import_data_column.file_requires != EXCLUDED.file_requires;

            RAISE DEBUG '[import.generate_external_ident_data_columns] Regular type "%": created/updated column "%_raw" with priority %',
                v_ident_type.code, v_ident_type.code, v_calculated_priority;

        ELSIF v_ident_type.shape = 'hierarchical' THEN
            -- Hierarchical: source_input maps to external_ident.idents (ltree)
            -- Per V7 recon + architect review: LTREE has its own internal
            -- limits (each label ≤ 256 bytes, full path many segments).
            -- target_pg_type='ltree' signals the analyse_length_limits
            -- procedure to skip the varchar bound check.
            v_labels_array := string_to_array(ltree2text(v_ident_type.labels), '.');
            v_num_labels := array_length(v_labels_array, 1);

            IF v_num_labels IS NULL OR v_num_labels = 0 THEN
                RAISE WARNING '[import.generate_external_ident_data_columns] Hierarchical type "%" has no labels, skipping', v_ident_type.code;
                CONTINUE;
            END IF;

            v_slot_base := v_base_priority + 2 + v_ident_type.priority * 11;

            v_label_index := 0;
            FOREACH v_label IN ARRAY v_labels_array
            LOOP
                v_calculated_priority := v_slot_base + v_label_index;

                -- dbmsxy: a label column is an identifier column of the file (file_requires); analysis
                -- checks a row gives all labels of the type or none.
                INSERT INTO public.import_data_column (step_id, column_name, column_type, purpose, is_nullable, is_uniquely_identifying, priority, target_pg_type, file_requires)
                VALUES (v_step_id, v_ident_type.code || '_' || v_label || '_raw', 'TEXT', 'source_input', true, true, v_calculated_priority, 'ltree', 'one_of_step')
                ON CONFLICT (step_id, column_name) DO UPDATE SET
                    priority = EXCLUDED.priority,
                    is_uniquely_identifying = EXCLUDED.is_uniquely_identifying,
                    column_type = EXCLUDED.column_type,
                    purpose = EXCLUDED.purpose,
                    target_pg_type = EXCLUDED.target_pg_type,
                    file_requires = EXCLUDED.file_requires
                WHERE public.import_data_column.priority != EXCLUDED.priority
                   OR public.import_data_column.column_type != EXCLUDED.column_type
                   OR public.import_data_column.purpose != EXCLUDED.purpose
                   OR public.import_data_column.target_pg_type IS DISTINCT FROM EXCLUDED.target_pg_type
                   OR public.import_data_column.file_requires != EXCLUDED.file_requires;

                RAISE DEBUG '[import.generate_external_ident_data_columns] Hierarchical type "%": created/updated column "%_%_raw" with priority % (target_pg_type=ltree)',
                    v_ident_type.code, v_ident_type.code, v_label, v_calculated_priority;

                v_label_index := v_label_index + 1;
            END LOOP;

            -- Generate internal path column (computed during analysis).
            v_calculated_priority := v_slot_base + v_num_labels;

            INSERT INTO public.import_data_column (step_id, column_name, column_type, purpose, is_nullable, is_uniquely_identifying, priority, target_pg_type)
            VALUES (v_step_id, v_ident_type.code || '_path', 'LTREE', 'internal', true, false, v_calculated_priority,
                    COALESCE(import.resolve_target_pg_type('external_idents', v_ident_type.code || '_path'), 'LTREE'))
            ON CONFLICT (step_id, column_name) DO UPDATE SET
                priority = EXCLUDED.priority,
                is_uniquely_identifying = EXCLUDED.is_uniquely_identifying,
                column_type = EXCLUDED.column_type,
                purpose = EXCLUDED.purpose,
                target_pg_type = EXCLUDED.target_pg_type
            WHERE public.import_data_column.priority != EXCLUDED.priority
               OR public.import_data_column.column_type != EXCLUDED.column_type
               OR public.import_data_column.purpose != EXCLUDED.purpose
               OR public.import_data_column.target_pg_type IS DISTINCT FROM EXCLUDED.target_pg_type;

            RAISE DEBUG '[import.generate_external_ident_data_columns] Hierarchical type "%": created/updated path column "%_path" with priority %',
                v_ident_type.code, v_ident_type.code, v_calculated_priority;
        END IF;
    END LOOP;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.generate_link_lu_data_columns()
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_step_id INT;
    v_ident_type RECORD;
    v_static_base INT;
BEGIN
    SELECT id INTO v_step_id FROM public.import_step WHERE code = 'link_establishment_to_legal_unit';
    IF v_step_id IS NULL THEN
        RAISE EXCEPTION 'link_establishment_to_legal_unit step not found, cannot generate data columns.';
        RETURN;
    END IF;

    -- STATBUS-314: a TARGETED lookup of the one known-static row this
    -- procedure has never written and never will -- NOT a MAX/aggregate
    -- over the step's contents, filtered or otherwise (that shape is only
    -- idempotent-by-filter, one purpose-value away from re-basing on its
    -- own output again). primary_for_legal_unit's priority is fixed
    -- forever by 20250505120000_import_populate_steps.up.sql's
    -- PARTITION BY step_code row-numbering over an immutable, already-
    -- released VALUES list, so this lookup can never drift and can never
    -- match a row this procedure itself inserts.
    SELECT idc.priority INTO STRICT v_static_base
    FROM public.import_data_column idc
    WHERE idc.step_id = v_step_id
      AND idc.column_name = 'primary_for_legal_unit';

    -- Priority is now a pure function of the static base and the ident
    -- type's own priority -- never of what this procedure has previously
    -- written -- matching the already-idempotent sibling
    -- (import.generate_stat_var_data_columns).
    FOR v_ident_type IN SELECT code, priority FROM public.external_ident_type_enabled ORDER BY priority
    LOOP
        -- dbmsxy: a file that may create establishments of a legal unit names that legal unit
        -- (file_requires).
        INSERT INTO public.import_data_column (step_id, column_name, column_type, purpose, is_nullable, is_uniquely_identifying, priority, target_pg_type, file_requires)
        VALUES (v_step_id, 'legal_unit_' || v_ident_type.code || '_raw', 'TEXT', 'source_input', true, false, v_static_base + v_ident_type.priority, 'TEXT', 'one_of_step_when_inserting')
        ON CONFLICT (step_id, column_name) DO UPDATE SET
            priority = EXCLUDED.priority,
            is_uniquely_identifying = EXCLUDED.is_uniquely_identifying,
            target_pg_type = EXCLUDED.target_pg_type,
            file_requires = EXCLUDED.file_requires;
    END LOOP;

    -- The 'legal_unit_id' pk_id column is statically defined in 20250505120000_import_populate_steps.up.sql
    -- and should not be managed by this dynamic lifecycle callback.
END;
$procedure$
;

END;
