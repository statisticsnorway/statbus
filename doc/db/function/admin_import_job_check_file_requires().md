```sql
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
```
