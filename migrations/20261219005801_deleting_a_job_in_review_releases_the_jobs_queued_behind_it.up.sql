BEGIN;

-- nzp2qd check 7: a job's end in any form, deletion included, releases the jobs held behind it.
CREATE FUNCTION admin.import_job_release_queued(ended_job_id integer)
RETURNS void
LANGUAGE plpgsql
AS $import_job_release_queued$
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
$import_job_release_queued$;
COMMENT ON FUNCTION admin.import_job_release_queued(integer) IS
'Releases the jobs queued behind a job whose review ended: re-enqueues every unfinished job, which returned without rescheduling while it saw a job waiting_for_review (admin.import_job_process). The one definition of that release. A job''s end in any form releases the queue: approval, rejection and cancellation (admin.import_job_state_change_after) and deletion (admin.import_job_deleted_release_queued).';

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
$function$;

CREATE FUNCTION admin.import_job_deleted_release_queued()
RETURNS trigger
LANGUAGE plpgsql
AS $import_job_deleted_release_queued$
BEGIN
    IF OLD.state = 'waiting_for_review' THEN
        PERFORM admin.import_job_release_queued(OLD.id);
    END IF;
    RETURN NULL;
END;
$import_job_deleted_release_queued$;
COMMENT ON FUNCTION admin.import_job_deleted_release_queued() IS
'A job deleted while waiting_for_review releases the jobs held behind it (admin.import_job_release_queued), as every other end of a review does: without it a deleted review left the queue waiting until another review ended.';
CREATE TRIGGER import_job_deleted_release_queued_trigger
    AFTER DELETE ON public.import_job
    FOR EACH ROW EXECUTE FUNCTION admin.import_job_deleted_release_queued();

END;
