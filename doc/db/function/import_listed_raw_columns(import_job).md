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
           -- bsxvn7: a data source the job chose is given to every row (admin.import_job_prepare).
           OR (item.target_data_column->>'column_name' = 'data_source_code_raw' AND job.default_data_source_code IS NOT NULL)
           OR EXISTS (SELECT 1 FROM public.import_job_column AS jc
                       WHERE jc.job_id = job.id AND jc.use = 'used'
                         AND jc.column_name = item.source_column->>'column_name'));
$function$
```
