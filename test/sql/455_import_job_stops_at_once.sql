-- hzxry8, gvbvh2: a person cancels (stops) an import job at once, at any stage. public.import_job_stop ends the
-- worker's running task for the job (its current batch rolls back), removes the job's queued tasks,
-- and marks the job stopped with who stopped it; the rows already written stay, and the worker
-- takes the next job. Before processing, stopping just ends the job.
-- Sessions: this one stops as an admin; "worker" runs the import queue through dblink.
\i test/setup.sql
\set ON_ERROR_STOP on
SET client_min_messages TO WARNING;
CREATE EXTENSION IF NOT EXISTS dblink;
RESET client_min_messages;

CREATE PROCEDURE test_455_new_job(p_slug text, p_rows integer) LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
  SELECT id, p_slug, '2025-01-01', 'infinity', 'Test 455 (hzxry8)', 'never'
    FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
  PERFORM public.import_job_accept_upload_columns(
      p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
      p_column_names => ARRAY['tax_ident', 'name']);
  IF p_rows > 0 THEN
    EXECUTE format($sql$INSERT INTO public.%I (tax_ident, name)
                   SELECT %L || lpad(g::text, 7, '0'), %L || g FROM generate_series(1, %s) AS g$sql$,
                   p_slug || '_upload', (10 + length(p_slug))::text, p_slug || ' ', p_rows);
  END IF;
END;
$$;

-- Waits until the job is in the state with at least the imported rows, then a little into its task.
CREATE PROCEDURE test_455_wait_for(p_slug text, p_state public.import_job_state, p_imported integer) LANGUAGE plpgsql AS $$
BEGIN
  FOR i IN 1..3000 LOOP
    EXIT WHEN EXISTS (SELECT 1 FROM public.import_job WHERE slug = p_slug AND state = p_state
                       AND COALESCE(imported_rows, 0) >= p_imported);
    PERFORM pg_sleep(0.02);
  END LOOP;
  PERFORM pg_sleep(0.2);
END;
$$;

CREATE VIEW test_455_job AS
SELECT j.slug, j.state, j.imported_rows
     , (SELECT u.email FROM auth.user AS u WHERE u.id = j.stopped_by_user_id) AS stopped_by
     , j.stopped_at IS NOT NULL AS has_stopped_at
     , (SELECT count(*) FROM worker.tasks AS t
         WHERE t.command IN ('import_job', 'import_job_process') AND (t.payload->>'job_id')::int = j.id
           AND t.state NOT IN ('completed', 'failed')) AS queued_tasks
  FROM public.import_job AS j;

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all
CALL test_455_new_job('import_455_analysing', 20000);
COMMIT;

\echo "455.1 a job stopped during analysis is stopped at once, with nothing written and nothing queued"
SELECT dblink_connect('worker', 'dbname=' || current_database() || ' application_name=worker') AS worker_connected;
SELECT dblink_send_query('worker', $$CALL worker.process_tasks(p_queue => 'import')$$) AS worker_started;
CALL test_455_wait_for('import_455_analysing', 'analysing_data', 0);
SELECT pid AS worker_pid FROM pg_stat_activity WHERE application_name = 'worker' AND datname = current_database() \gset
-- gvbvh2: the app's Import indicator follows the worker_status channel; "listener" hears it.
SELECT dblink_connect('listener', 'dbname=' || current_database() || ' application_name=listener') AS listener_connected;
SELECT dblink_exec('listener', 'LISTEN worker_status') AS listening;

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
SET LOCAL lock_timeout = '8s';
SELECT state FROM public.import_job_stop((SELECT id FROM public.import_job WHERE slug = 'import_455_analysing'));
COMMIT;

\echo "455.1b cancelling reports that no import runs, so the Import indicator clears (gvbvh2)"
SELECT polled FROM dblink('listener', 'SELECT true') AS t(polled boolean);
SELECT notify_name, extra::jsonb AS payload
  FROM dblink_get_notify('listener')
 WHERE extra::jsonb->>'type' = 'is_importing';
SELECT dblink_disconnect('listener');

SELECT count(*) AS worker_session_left FROM pg_stat_activity WHERE pid = :worker_pid;
SELECT dblink_disconnect('worker');
SELECT * FROM test_455_job WHERE slug = 'import_455_analysing';
SELECT count(*) AS legal_units FROM public.legal_unit;

\echo "455.2 a job stopped during processing keeps the batches it committed, and no later batch is written"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
CALL test_455_new_job('import_455_processing', 20000);
COMMIT;
SELECT dblink_connect('worker', 'dbname=' || current_database() || ' application_name=worker') AS worker_connected;
SELECT dblink_send_query('worker', $$CALL worker.process_tasks(p_queue => 'import')$$) AS worker_started;
CALL test_455_wait_for('import_455_processing', 'processing_data', 1);

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
SET LOCAL lock_timeout = '8s';
SELECT state FROM public.import_job_stop((SELECT id FROM public.import_job WHERE slug = 'import_455_processing'));
COMMIT;
SELECT dblink_disconnect('worker');

SELECT slug, state, stopped_by, has_stopped_at, queued_tasks, imported_rows > 0 AS some_rows_imported
     , imported_rows < 20000 AS stopped_before_the_end
  FROM test_455_job WHERE slug = 'import_455_processing';
SELECT (SELECT count(*) FROM public.legal_unit) = (SELECT imported_rows FROM public.import_job WHERE slug = 'import_455_processing')
       AS legal_units_are_the_imported_rows;
-- Nothing more runs for the stopped job.
CALL worker.process_tasks(p_queue => 'import');
SELECT (SELECT count(*) FROM public.legal_unit) = (SELECT imported_rows FROM public.import_job WHERE slug = 'import_455_processing')
       AS no_later_batch_written;

\echo "455.3 a job stopped before processing just ends"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
CALL test_455_new_job('import_455_waiting', 0);
SELECT state FROM public.import_job_stop((SELECT id FROM public.import_job WHERE slug = 'import_455_waiting'));
COMMIT;
SELECT slug, state, imported_rows, stopped_by, queued_tasks FROM test_455_job WHERE slug = 'import_455_waiting';

\echo "455.4 a finished or stopped job cannot be stopped"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
SAVEPOINT s;
\set ON_ERROR_STOP off
SELECT state FROM public.import_job_stop((SELECT id FROM public.import_job WHERE slug = 'import_455_waiting'));
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT s;
COMMIT;

\echo "455.5 the worker takes the next job, which runs to completion"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
CALL test_455_new_job('import_455_next', 200);
COMMIT;

\echo "455.4b a user cannot stop another user's job"
BEGIN;
CALL test.set_user_from_email('test.regular@statbus.org');
SAVEPOINT s;
\set ON_ERROR_STOP off
SELECT state FROM public.import_job_stop((SELECT id FROM public.import_job WHERE slug = 'import_455_next'));
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT s;
COMMIT;
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, queued_tasks FROM test_455_job WHERE slug = 'import_455_next';

\echo "455.6 the state stopped is a final state, explained on the type"
SELECT 'stopped' = ANY (enum_range(NULL::public.import_job_state)::text[]) AS has_stopped;
