```sql
CREATE OR REPLACE FUNCTION admin.import_job_state_change_after()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    -- Enqueue the job itself when transitioning from user action states. A rejected job is enqueued
    -- too, so the worker moves it on to finished (admin.import_job_process), its final state (nzp2qd).
    IF (OLD.state = 'waiting_for_upload' AND NEW.state = 'upload_completed') OR
       (OLD.state = 'waiting_for_review' AND NEW.state IN ('approved', 'rejected')) THEN
        PERFORM admin.enqueue_import_job_process(NEW.id);
    END IF;

    -- When a review ends, by approval, rejection or cancellation (public.import_job_stop, from the
    -- app or a script), the jobs held behind it are released (admin.import_job_release_queued).
    IF OLD.state = 'waiting_for_review' AND NEW.state IS DISTINCT FROM 'waiting_for_review' THEN
        PERFORM admin.import_job_release_queued(NEW.id);
    END IF;

    RETURN NEW;
END;
$function$
```
