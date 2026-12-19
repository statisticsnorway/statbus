```sql
CREATE OR REPLACE FUNCTION admin.import_job_release_queued(ended_job_id integer)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_blocked_job record;
BEGIN
    FOR v_blocked_job IN
        SELECT id FROM public.import_job
         WHERE id <> import_job_release_queued.ended_job_id
           AND state IN ('upload_completed', 'preparing_data', 'analysing_data', 'processing_data')
         ORDER BY priority, id
    LOOP
        PERFORM admin.enqueue_import_job_process(v_blocked_job.id);
    END LOOP;
END;
$function$
```
