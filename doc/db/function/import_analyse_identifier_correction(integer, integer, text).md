```sql
CREATE OR REPLACE PROCEDURE import.analyse_identifier_correction(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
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
$procedure$
```
