```sql
CREATE OR REPLACE FUNCTION public.corrections_applied_job(job import_job)
 RETURNS SETOF import_job
 LANGUAGE sql
 STABLE ROWS 1
AS $function$
    SELECT d.* FROM public.import_job AS d
     WHERE job.definition_snapshot->'import_definition'->>'mode' = 'identifier_correction'
       AND job.state = 'finished'
       AND d.derived_from_job_id = job.derived_from_job_id
       AND d.id > job.id
     ORDER BY d.id DESC
     LIMIT 1;
$function$
```
