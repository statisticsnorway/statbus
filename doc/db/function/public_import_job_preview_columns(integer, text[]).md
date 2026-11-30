```sql
CREATE OR REPLACE FUNCTION public.import_job_preview_columns(p_job_id integer, p_column_names text[])
 RETURNS TABLE(ordinal integer, column_name text, use import_job_column_use, data_column text, reason text)
 LANGUAGE sql
 STABLE
AS $function$
    SELECT u.*
      FROM public.import_job AS j,
           import.file_column_uses(job => j, column_names => p_column_names) AS u
     WHERE j.id = p_job_id
     ORDER BY u.ordinal;
$function$
```
