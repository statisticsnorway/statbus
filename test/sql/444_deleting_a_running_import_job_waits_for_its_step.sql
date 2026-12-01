-- ppy1eb: deleting an import job while the worker runs one of its steps takes turns with the step.
-- The step locks the job's row before the job's tables, the order a DELETE takes them (the row, then
-- admin.import_job_cleanup drops the tables), so the DELETE waits for the step's commit and removes
-- the job and its tables. A task queued for a job deleted since has nothing to do and completes.
-- Sessions: this one deletes; "worker" runs the import queue through dblink, as on a running box.
\i test/setup.sql
\set ON_ERROR_STOP on
SET client_min_messages TO WARNING;
CREATE EXTENSION IF NOT EXISTS dblink;
RESET client_min_messages;

-- The sample data and the job are written as the admin, in one transaction (set_user_from_email is
-- SET LOCAL), and committed so the worker session sees them.
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- A job with enough rows that its first steps run long enough to delete it during one.
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_444', '2025-01-01', 'infinity', 'Test 444 (ppy1eb)', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_444'),
    p_column_names => ARRAY['tax_ident', 'name']);
INSERT INTO public.import_444_upload (tax_ident, name)
SELECT lpad(g::text, 9, '4'), 'Unit 444 ' || g FROM generate_series(1, 20000) AS g;
COMMIT;

SELECT dblink_connect('worker', 'dbname=' || current_database()) AS worker_connected;

\echo "444.1 a job deleted while the worker runs its step is deleted once the step commits, with its tables"
SELECT dblink_send_query('worker', $$CALL worker.process_tasks(p_queue => 'import')$$) AS worker_started;
-- The worker has claimed the job's task (its claim commits on its own) and is inside the step.
DO $$
BEGIN
  FOR i IN 1..200 LOOP
    EXIT WHEN EXISTS (SELECT 1 FROM worker.tasks WHERE command = 'import_job_process' AND state = 'processing');
    PERFORM pg_sleep(0.02);
  END LOOP;
END;
$$;
SELECT pg_sleep(0.3);
DELETE FROM public.import_job WHERE slug = 'import_444';
SELECT * FROM dblink_get_result('worker') AS t(result text);
SELECT count(*) AS worker_rest FROM dblink_get_result('worker') AS t(result text);

SELECT count(*) AS jobs_left FROM public.import_job WHERE slug = 'import_444';
SELECT count(*) AS tables_left FROM pg_catalog.pg_class
 WHERE relname IN ('import_444_upload', 'import_444_data') AND relkind = 'r';

\echo "444.2 the task queued for the deleted job completes with nothing to do"
SELECT * FROM dblink('worker', $$CALL worker.process_tasks(p_queue => 'import')$$) AS t(result text);
SELECT state, error, count(*) AS tasks
  FROM worker.tasks WHERE command = 'import_job_process'
 GROUP BY state, error ORDER BY state;

SELECT dblink_disconnect('worker');
