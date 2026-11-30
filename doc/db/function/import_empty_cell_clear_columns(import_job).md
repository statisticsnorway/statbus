```sql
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
```
