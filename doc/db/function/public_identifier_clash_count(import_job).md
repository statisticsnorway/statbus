```sql
CREATE OR REPLACE FUNCTION public.identifier_clash_count(job import_job)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
    SELECT CASE WHEN job.state IN ('finished', 'waiting_for_review', 'approved', 'rejected', 'processing_data', 'stopped')
                     AND job.error_count > 0
                THEN (SELECT count(DISTINCT c.row_id)::integer FROM public.import_job_identifier_clashes(job.id) AS c)
                ELSE 0 END;
$function$
```
