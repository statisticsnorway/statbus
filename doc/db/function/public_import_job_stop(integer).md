```sql
CREATE OR REPLACE FUNCTION public.import_job_stop(job_id integer)
 RETURNS import_job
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
        RAISE EXCEPTION 'Only the user who made import job % or an admin can cancel it.', job_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_job.state IN ('finished', 'failed', 'stopped') THEN
        RAISE EXCEPTION 'Import job % is already %; only a running job can be cancelled.', job_id,
            CASE v_job.state WHEN 'stopped' THEN 'cancelled' ELSE v_job.state::text END;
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
            RAISE LOG '[Job %] Cancelled by user %: ending the worker''s step in backend %', job_id, v_uid, v_pid;
            PERFORM pg_terminate_backend(v_pid, 10000);
        END LOOP;
        BEGIN
            SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = job_id FOR UPDATE NOWAIT;
            EXIT;
        EXCEPTION WHEN lock_not_available THEN
            v_attempt := v_attempt + 1;
            IF v_attempt >= 100 THEN
                RAISE EXCEPTION 'Import job % could not be cancelled: its row stays locked.', job_id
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
    -- The worker's step was ended before it could report; report for it, so the Import indicator
    -- clears when no other import runs (sent at commit).
    CALL worker.notify_is_importing_stop();
    RETURN v_job;
END;
$function$
```
