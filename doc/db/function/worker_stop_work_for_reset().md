```sql
CREATE OR REPLACE FUNCTION worker.stop_work_for_reset()
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
    v_stopped jsonb;
    v_pid integer;
    v_attempt integer := 0;
BEGIN
    -- The work a person would see stopped: the unfinished top-level import and recalculation
    -- tasks, as Upgrade Now names them (app/src/app/admin/upgrades/interrupted-work.ts).
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
               'command', t.command, 'state', t.state,
               'started_at', COALESCE(t.process_start_at, t.created_at)) ORDER BY t.id), '[]'::jsonb)
      INTO v_stopped
      FROM worker.tasks AS t
      JOIN worker.command_registry AS cr ON cr.command = t.command
     WHERE t.parent_id IS NULL
       AND cr.queue IN ('import', 'analytics')
       AND t.state IN ('processing', 'waiting', 'interrupted');

    -- Each task holds the advisory lock hashtext('migrate_up') shared from its claim to its commit
    -- (worker.process_tasks), the turn-taking ./sb migrate up uses. Ending the backends of the
    -- running tasks rolls them back, as stopping the worker for an upgrade does; holding the lock
    -- exclusively for this transaction makes the worker yield (worker.yielded_to_migrate) and wait
    -- until reset commits. A task claimed between the two is ended on the next round.
    LOOP
        FOR v_pid IN
            SELECT DISTINCT t.worker_pid
              FROM worker.tasks AS t
              JOIN pg_stat_activity AS a ON a.pid = t.worker_pid
             WHERE t.state = 'processing'
               AND t.worker_pid <> pg_backend_pid()
        LOOP
            RAISE LOG 'Reset ends the worker''s running task in backend %', v_pid;
            PERFORM pg_terminate_backend(v_pid, 10000);
        END LOOP;
        EXIT WHEN pg_try_advisory_xact_lock(hashtext('migrate_up'));
        v_attempt := v_attempt + 1;
        IF v_attempt >= 100 THEN
            RAISE EXCEPTION 'Reset could not stop the worker: the lock migrate_up stays held'
                USING HINT = 'A database migration may be running (./sb migrate up). Try the reset again when it has finished.';
        END IF;
        PERFORM pg_sleep(0.1);
    END LOOP;

    -- The import and recalculation work refers to the rows reset deletes: each unfinished task tree
    -- of those queues goes, the finished history stays.
    WITH RECURSIVE tree AS (
        SELECT t.id
          FROM worker.tasks AS t
          JOIN worker.command_registry AS cr ON cr.command = t.command
         WHERE t.parent_id IS NULL
           AND cr.queue IN ('import', 'analytics')
           AND t.state NOT IN ('completed', 'failed')
        UNION ALL
        SELECT c.id FROM worker.tasks AS c JOIN tree ON c.parent_id = tree.id
    )
    DELETE FROM worker.tasks WHERE id IN (SELECT id FROM tree);

    -- A task of another queue whose backend was ended reruns, as after a worker restart
    -- (worker.reset_abandoned_processing_tasks).
    UPDATE worker.tasks
       SET state = 'interrupted', worker_pid = NULL, process_start_at = NULL,
           error = NULL, process_duration_ms = NULL
     WHERE state = 'processing'
       AND worker_pid IS DISTINCT FROM pg_backend_pid();

    -- The derive state as a fresh database has it: no pending changes of deleted units, and the next
    -- derive recounts every facet (the defaults of worker.statistical_unit_facet_state and
    -- worker.statistical_history_facet_delta_state).
    TRUNCATE worker.base_change_log, worker.statistical_unit_facet_slot_before;
    UPDATE worker.base_change_log_has_pending SET has_pending = false WHERE has_pending;
    UPDATE worker.statistical_unit_facet_state SET recount_all = true, recount_slots = '{}'
     WHERE NOT recount_all OR recount_slots <> '{}';
    UPDATE worker.statistical_history_facet_delta_state
       SET flushed_generation = 0, rebuild_generation = NULL, rebuild_needed = false
     WHERE flushed_generation <> 0 OR rebuild_generation IS NOT NULL OR rebuild_needed;

    -- The app's worker status follows at commit.
    CALL worker.notify_task_progress();
    CALL worker.notify_is_importing_stop();

    RETURN v_stopped;
END;
$function$
```
