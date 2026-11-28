```sql
CREATE OR REPLACE FUNCTION admin.import_job_check_clear_columns()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_refused text[];
    v_incomplete text[];
BEGIN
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
```
