-- gvbvh2: restore the stop wording and the function without its import status report.
BEGIN;

CREATE OR REPLACE FUNCTION public.import_job_stop(job_id integer)
 RETURNS public.import_job
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_job public.import_job;
    -- The caller's role: auth.uid() reads current_user, which is this function's owner here, while
    -- the role setting stays the caller's (PostgREST sets it to the user's email; 'none' for a
    -- database session without a role, such as a script as postgres).
    v_caller_role text := current_setting('role');
    v_uid integer := (SELECT u.id FROM auth.user AS u WHERE u.email = current_setting('role'));
    v_pid integer;
    v_attempt integer := 0;
BEGIN
    SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % does not exist.', job_id USING ERRCODE = 'no_data_found';
    END IF;
    -- Who may stop a job is who may change it (the policies on public.import_job): an admin any
    -- job, another user their own; a database session without a role (a script as postgres) any.
    IF (v_caller_role = 'none'
        OR v_job.user_id = v_uid
        OR EXISTS (SELECT 1 FROM auth.user AS u WHERE u.id = v_uid AND u.statbus_role = 'admin_user')) IS NOT TRUE THEN
        RAISE EXCEPTION 'Only the user who made import job % or an admin can stop it.', job_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_job.state IN ('finished', 'failed', 'stopped') THEN
        RAISE EXCEPTION 'Import job % is already %; only a running job can be stopped.', job_id, v_job.state;
    END IF;

    -- The worker's step for the job holds the job's row from its start to its commit
    -- (admin.import_job_process). Ending that step's backend rolls back its batch, as reset ends
    -- the worker's running work (worker.stop_work_for_reset); the row is then free. A step claimed
    -- in between is ended on the next round.
    LOOP
        FOR v_pid IN
            SELECT DISTINCT t.worker_pid
              FROM worker.tasks AS t
              JOIN pg_catalog.pg_stat_activity AS a ON a.pid = t.worker_pid
             WHERE t.state = 'processing'
               AND t.command IN ('import_job', 'import_job_process')
               AND (t.payload->>'job_id')::integer = job_id
               AND t.worker_pid <> pg_backend_pid()
        LOOP
            RAISE LOG '[Job %] Stopped by user %: ending the worker''s step in backend %', job_id, v_uid, v_pid;
            PERFORM pg_terminate_backend(v_pid, 10000);
        END LOOP;
        BEGIN
            SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = job_id FOR UPDATE NOWAIT;
            EXIT;
        EXCEPTION WHEN lock_not_available THEN
            v_attempt := v_attempt + 1;
            IF v_attempt >= 100 THEN
                RAISE EXCEPTION 'Import job % could not be stopped: its row stays locked.', job_id
                    USING HINT = 'Try again in a moment.';
            END IF;
            PERFORM pg_sleep(0.1);
        END;
    END LOOP;

    -- No further step runs: the job's unfinished tasks go, with their children.
    WITH RECURSIVE tree AS (
        SELECT t.id
          FROM worker.tasks AS t
         WHERE t.command IN ('import_job', 'import_job_process')
           AND (t.payload->>'job_id')::integer = job_id
           AND t.state NOT IN ('completed', 'failed')
        UNION
        SELECT c.id FROM worker.tasks AS c JOIN tree ON c.parent_id = tree.id
    )
    DELETE FROM worker.tasks WHERE id IN (SELECT id FROM tree);

    UPDATE public.import_job AS j
       SET state = 'stopped', stopped_at = clock_timestamp(), stopped_by_user_id = v_uid
     WHERE j.id = job_id
    RETURNING * INTO v_job;
    RETURN v_job;
END;
$function$;

COMMENT ON FUNCTION public.import_job_stop(integer) IS
'Stops an import job at once, at any stage before it ends: the worker''s running step for the job is ended (its current batch rolls back), the job''s queued tasks are removed, and the job is marked stopped with who stopped it and when. The rows of batches already committed stay (imported_rows counts them); a stopped job is undone by reset or by a new import. Callable by the job''s user or an admin.';

COMMENT ON TYPE public.import_job_state IS
'The stages of an import job. waiting_for_upload: the job awaits its file. upload_completed, preparing_data, analysing_data: the worker reads and checks the rows. waiting_for_review: analysis is done and the job waits for a person (import_job.review); approved or rejected is their answer. processing_data: the worker writes the rows in batches. The job ends in one of three final states: finished (every row is done; rejected jobs and jobs whose analysis found an error end here too), failed (the worker could not run it), or stopped (a person stopped it, public.import_job_stop: the batch running then rolled back, the batches before it stay, stopped_by_user_id and stopped_at say who and when).';

COMMENT ON COLUMN public.import_job.stopped_at IS 'When a person stopped the job (state stopped, public.import_job_stop); NULL for a job not stopped.';
COMMENT ON COLUMN public.import_job.stopped_by_user_id IS 'The user who stopped the job (public.import_job_stop); NULL when not stopped or when that user was deleted.';

END;
