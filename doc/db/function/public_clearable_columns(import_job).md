```sql
CREATE OR REPLACE FUNCTION public.clearable_columns(job import_job)
 RETURNS text[]
 LANGUAGE sql
 STABLE
AS $function$
    SELECT COALESCE(array_agg(item.source_column->>'column_name' ORDER BY (item.source_column->>'priority')::integer), ARRAY[]::text[])
      FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
           AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
      JOIN import.clearable_raw_columns() AS c ON c.raw_column = item.target_data_column->>'column_name'
     WHERE item.target_data_column->>'purpose' = 'source_input'
       AND item.source_column IS NOT NULL;
$function$
```
