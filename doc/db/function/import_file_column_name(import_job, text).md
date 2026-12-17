```sql
CREATE OR REPLACE FUNCTION import.file_column_name(job import_job, p_data_column text)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
    SELECT COALESCE(
        (SELECT m->'source_column'->>'column_name'
           FROM jsonb_array_elements(job.definition_snapshot->'import_mapping_list') AS l(m)
          WHERE m->'target_data_column'->>'column_name' = p_data_column
            AND m->'source_column'->>'column_name' IS NOT NULL
          LIMIT 1),
        regexp_replace(p_data_column, '_raw$', ''));
$function$
```
