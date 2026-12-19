-- skvfnn: ./sb migrate up and the worker take turns on the advisory lock hashtext('migrate_up').
-- migrate up holds it exclusively for its run; worker.process_tasks holds it shared from claiming a
-- task to that task's commit. A migration waits only for the task already running, no task starts
-- while it runs, and the recalculations migrations request merge into one pending collect_changes.
-- Sessions: this one (the observer and the migration's own transaction), "worker" and "migrate"
-- through dblink, each a separate top-level session as on a running box.
\i test/setup.sql
\set ON_ERROR_STOP on
SET client_min_messages TO WARNING;
CREATE EXTENSION IF NOT EXISTS dblink;

-- A queue of its own and a task that runs long enough to be observed while it runs.
INSERT INTO worker.queue_registry (queue, description) VALUES ('test_turns', 'skvfnn test queue');
CREATE PROCEDURE public.test_turns_sleep(IN p_payload jsonb, INOUT p_info jsonb DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_sleep((p_payload->>'seconds')::numeric);
END;
$$;
INSERT INTO worker.command_registry (command, handler_procedure, queue)
VALUES ('test_turns_sleep', 'public.test_turns_sleep', 'test_turns');
RESET client_min_messages;

SELECT dblink_connect('worker', 'dbname=' || current_database()) AS worker_connected;
SELECT dblink_connect('migrate', 'dbname=' || current_database()) AS migrate_connected;

\echo "424.1 a migration waits for the running task, no other task starts, and it gets the lock at that task's commit"
INSERT INTO worker.tasks (command, payload) VALUES
  ('test_turns_sleep', '{"command": "test_turns_sleep", "seconds": 2}'),
  ('test_turns_sleep', '{"command": "test_turns_sleep", "seconds": 0}');

SELECT dblink_send_query('worker', $$CALL worker.process_tasks(p_queue => 'test_turns', p_batch_size => 10)$$) AS worker_started;

-- The worker has claimed the first task (its claim commits on its own).
DO $$
BEGIN
  FOR i IN 1..100 LOOP
    EXIT WHEN EXISTS (SELECT 1 FROM worker.tasks WHERE command = 'test_turns_sleep' AND state = 'processing');
    PERFORM pg_sleep(0.05);
  END LOOP;
END;
$$;

SELECT dblink_send_query('migrate', $$SELECT pg_advisory_lock(hashtext('migrate_up'))$$) AS migrate_requested_lock;
SELECT pg_sleep(0.3);

SELECT l.granted AS migrate_lock_granted_while_task_runs
  FROM pg_locks AS l
 WHERE l.locktype = 'advisory' AND l.objid = hashtext('migrate_up')::oid AND l.mode = 'ExclusiveLock';

SELECT * FROM dblink_get_result('worker') AS t(result text);
SELECT * FROM dblink_get_result('migrate') AS t(locked text);
-- The end of each asynchronous result, so each connection takes its next command.
SELECT count(*) AS worker_rest FROM dblink_get_result('worker') AS t(result text);
SELECT count(*) AS migrate_rest FROM dblink_get_result('migrate') AS t(locked text);

SELECT payload->>'seconds' AS seconds, state
  FROM worker.tasks WHERE command = 'test_turns_sleep' ORDER BY id;

SELECT l.granted AS migrate_holds_lock
  FROM pg_locks AS l
 WHERE l.locktype = 'advisory' AND l.objid = hashtext('migrate_up')::oid AND l.mode = 'ExclusiveLock';

\echo "424.2 two full recalculations requested while migrate holds the lock leave one pending collect_changes, which the worker does not start"
-- A unit to derive: on an empty database enqueue_derive_statistical_unit_all schedules nothing.
SET client_min_messages TO WARNING;
INSERT INTO public.enterprise (short_name, edit_by_user_id)
SELECT 'turns', id FROM auth.user WHERE email = 'test.admin@statbus.org';
RESET client_min_messages;
SELECT worker.enqueue_derive_statistical_unit_all() IS NOT NULL AS first_migration_requested;
SELECT worker.enqueue_derive_statistical_unit_all() IS NOT NULL AS second_migration_requested;

SELECT * FROM dblink('worker', $$CALL worker.process_tasks(p_queue => 'analytics', p_batch_size => 10)$$) AS t(result text);
SELECT * FROM dblink('worker', $$SELECT current_setting('worker.yielded_to_migrate')$$) AS t(worker_yielded_to_migrate text);

SELECT state, payload->>'valid_ranges' AS valid_ranges, count(*) AS tasks
  FROM worker.tasks WHERE command = 'collect_changes' GROUP BY state, payload->>'valid_ranges';

\echo "424.3 a migration's inline CALL worker.process_tasks() inside its transaction processes its tasks under migrate's lock"
BEGIN;
INSERT INTO worker.tasks (command, payload) VALUES ('test_turns_sleep', '{"command": "test_turns_sleep", "seconds": 0}');
CALL worker.process_tasks(p_queue => 'test_turns');
SELECT state, count(*) AS tasks FROM worker.tasks WHERE command = 'test_turns_sleep' GROUP BY state ORDER BY state;
COMMIT;

\echo "424.4 a task queued while migrate holds the lock waits, and the worker runs it once migrate releases the lock"
INSERT INTO worker.tasks (command, payload) VALUES ('test_turns_sleep', '{"command": "test_turns_sleep", "seconds": 0}');
SELECT * FROM dblink('worker', $$CALL worker.process_tasks(p_queue => 'test_turns', p_batch_size => 10)$$) AS t(result text);
SELECT state, count(*) AS tasks FROM worker.tasks WHERE command = 'test_turns_sleep' GROUP BY state ORDER BY state;
SELECT * FROM dblink('migrate', $$SELECT pg_advisory_unlock(hashtext('migrate_up'))$$) AS t(unlocked boolean);
SELECT * FROM dblink('worker', $$CALL worker.process_tasks(p_queue => 'test_turns', p_batch_size => 10)$$) AS t(result text);
SELECT * FROM dblink('worker', $$SELECT current_setting('worker.yielded_to_migrate')$$) AS t(worker_yielded_to_migrate text);
SELECT state, count(*) AS tasks FROM worker.tasks WHERE command = 'test_turns_sleep' GROUP BY state ORDER BY state;

\echo "424.5 a migration's own session holds the worker off without migrate_up, as when the ./sb that started it was killed"
-- "migrate" plays the migration's psql session (cli/internal/migrate runPsqlFile); its ./sb is gone,
-- so nobody holds migrate_up.
SELECT * FROM dblink('migrate', $$SELECT pg_advisory_lock(hashtext('migrate_sql'))$$) AS t(locked text);
INSERT INTO worker.tasks (command, payload) VALUES ('test_turns_sleep', '{"command": "test_turns_sleep", "seconds": 0}');
SELECT * FROM dblink('worker', $$CALL worker.process_tasks(p_queue => 'test_turns', p_batch_size => 10)$$) AS t(result text);
SELECT * FROM dblink('worker', $$SELECT current_setting('worker.yielded_to_migrate')$$) AS t(worker_yielded_to_migrate text);
SELECT state, count(*) AS tasks FROM worker.tasks WHERE command = 'test_turns_sleep' GROUP BY state ORDER BY state;
-- The yielding worker holds neither lock, so migrate up can take migrate_up while the session runs.
SELECT count(*) AS locks_held_by_worker
  FROM pg_locks AS l JOIN pg_stat_activity AS a USING (pid)
 WHERE l.locktype = 'advisory' AND l.objid IN (hashtext('migrate_up')::oid, hashtext('migrate_sql')::oid)
   AND a.pid = (SELECT pid FROM dblink('worker', 'SELECT pg_backend_pid()') AS t(pid int));
-- The migration's session ends.
SELECT * FROM dblink('migrate', $$SELECT pg_advisory_unlock(hashtext('migrate_sql'))$$) AS t(unlocked boolean);
SELECT * FROM dblink('worker', $$CALL worker.process_tasks(p_queue => 'test_turns', p_batch_size => 10)$$) AS t(result text);
SELECT state, count(*) AS tasks FROM worker.tasks WHERE command = 'test_turns_sleep' GROUP BY state ORDER BY state;

SELECT dblink_disconnect('worker');
SELECT dblink_disconnect('migrate');
