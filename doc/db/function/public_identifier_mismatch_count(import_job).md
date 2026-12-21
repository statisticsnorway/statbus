```sql
CREATE OR REPLACE FUNCTION public.identifier_mismatch_count(job import_job)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
    SELECT CASE WHEN job.state IN ('finished', 'failed', 'waiting_for_review', 'approved', 'rejected', 'processing_data', 'stopped')
                     AND job.error_count > 0
                THEN (SELECT count(*)::integer FROM public.import_job_identifier_mismatches(job.id))
                ELSE 0 END;
$function$
```
