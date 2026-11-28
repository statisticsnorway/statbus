```sql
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
           OR (item.source_column->>'column_name') = ANY (job.upload_columns));
$function$
```
