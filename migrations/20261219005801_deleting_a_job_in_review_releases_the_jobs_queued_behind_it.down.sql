BEGIN;

DROP TRIGGER import_job_deleted_release_queued_trigger ON public.import_job;
DROP FUNCTION admin.import_job_deleted_release_queued();
CREATE OR REPLACE FUNCTION admin.import_job_state_change_after()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_blocked_job RECORD;
BEGIN
    -- Enqueue the job itself when transitioning from user action states. A rejected job is enqueued
    -- too, so the worker moves it on to finished (admin.import_job_process), its final state (nzp2qd).
    IF (OLD.state = 'waiting_for_upload' AND NEW.state = 'upload_completed') OR
       (OLD.state = 'waiting_for_review' AND NEW.state IN ('approved', 'rejected')) THEN
        PERFORM admin.enqueue_import_job_process(NEW.id);
    END IF;

    -- When a review ends, by approval, rejection or cancellation (public.import_job_stop, from the
    -- app or a script), re-enqueue all blocked jobs (nzp2qd). These jobs returned without
    -- rescheduling because they saw a waiting_for_review job.
    IF OLD.state = 'waiting_for_review' AND NEW.state IS DISTINCT FROM 'waiting_for_review' THEN
        FOR v_blocked_job IN
            SELECT id FROM public.import_job
            WHERE id <> NEW.id
              AND state IN ('upload_completed', 'preparing_data', 'analysing_data', 'processing_data')
            ORDER BY priority, id
        LOOP
            PERFORM admin.enqueue_import_job_process(v_blocked_job.id);
        END LOOP;
    END IF;

    RETURN NEW;
END;
$function$;

DROP FUNCTION admin.import_job_release_queued(integer);

END;
