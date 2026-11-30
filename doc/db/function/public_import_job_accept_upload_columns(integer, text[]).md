```sql
CREATE OR REPLACE FUNCTION public.import_job_accept_upload_columns(p_job_id integer, p_column_names text[])
 RETURNS SETOF import_job_column
 LANGUAGE sql
AS $function$
    SELECT * FROM admin.import_job_state_file_columns(p_job_id => p_job_id, p_column_names => p_column_names);
$function$
```
