-- pprqev: reset works whenever it is pressed, also while the worker is busy. Reset stops the
-- worker's running task first (its transaction rolls back), holds back new tasks until it commits,
-- removes the import and recalculation work it makes void, and leaves the derived state as a fresh
-- database has it, so the next import runs to completion and its facets match a recount.
-- Sessions: this one resets as an admin with the role's lock_timeout (as PostgREST runs it);
-- "worker" runs the queues through dblink, as on a running box.
\i test/setup.sql
\set ON_ERROR_STOP on
SET client_min_messages TO WARNING;
CREATE EXTENSION IF NOT EXISTS dblink;
RESET client_min_messages;

-- Getting started and two jobs, written as the admin and committed so the worker session sees them.
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_453_running', '2025-01-01', 'infinity', 'Test 453 (pprqev)', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_453_running'),
    p_column_names => ARRAY['tax_ident', 'name']);
INSERT INTO public.import_453_running_upload (tax_ident, name)
SELECT lpad(g::text, 9, '5'), 'Unit 453 ' || g FROM generate_series(1, 20000) AS g;
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_453_queued', '2025-01-01', 'infinity', 'Test 453 (pprqev)', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_453_queued'),
    p_column_names => ARRAY['tax_ident', 'name']);
INSERT INTO public.import_453_queued_upload (tax_ident, name)
SELECT lpad(g::text, 9, '6'), 'Queued 453 ' || g FROM generate_series(1, 100) AS g;
COMMIT;

-- The worker's state: its unfinished import and recalculation tasks, and the derive state a fresh
-- database starts from (worker.statistical_unit_facet_state, statistical_history_facet_delta_state).
CREATE VIEW test_453_worker_state AS
SELECT (SELECT count(*) FROM worker.tasks AS t JOIN worker.command_registry AS cr USING (command)
         WHERE cr.queue IN ('import', 'analytics') AND t.state NOT IN ('completed', 'failed')) AS unfinished_tasks
     , (SELECT count(*) FROM worker.tasks WHERE state = 'failed') AS failed_tasks
     , (SELECT count(*) FROM worker.base_change_log) AS change_log
     , (SELECT has_pending FROM worker.base_change_log_has_pending) AS change_log_pending
     , (SELECT count(*) FROM public.statistical_unit_staging) AS unit_staging
     , (SELECT recount_all AND recount_slots = '{}' FROM worker.statistical_unit_facet_state) AS facet_state_fresh
     , (SELECT count(*) FROM worker.statistical_unit_facet_slot_before) AS facet_slot_before
     , (SELECT rebuild_generation IS NULL AND NOT rebuild_needed FROM worker.statistical_history_facet_delta_state) AS history_state_fresh;

CREATE VIEW test_453_register AS
SELECT (SELECT count(*) FROM public.import_job) AS import_jobs
     , (SELECT count(*) FROM pg_catalog.pg_class WHERE relname LIKE 'import_453_%' AND relkind = 'r') AS job_tables
     , (SELECT count(*) FROM public.legal_unit) AS legal_units
     , (SELECT count(*) FROM public.enterprise) AS enterprises
     , (SELECT count(*) FROM public.statistical_unit) AS statistical_units
     , (SELECT count(*) FROM public.statistical_unit_facet) AS facets;

-- Waits until the worker runs a task of one of the commands, then a little into it.
CREATE PROCEDURE test_453_wait_for_running(p_commands text[]) LANGUAGE plpgsql AS $$
BEGIN
  FOR i IN 1..1000 LOOP
    EXIT WHEN EXISTS (SELECT 1 FROM worker.tasks WHERE command = ANY (p_commands) AND state = 'processing');
    PERFORM pg_sleep(0.02);
  END LOOP;
  PERFORM pg_sleep(0.3);
END;
$$;

\echo "453.1 reset during an import stops the running step, and the register is empty"
SELECT dblink_connect('worker', 'dbname=' || current_database() || ' application_name=worker') AS worker_connected;
SELECT dblink_send_query('worker', $$CALL worker.process_tasks(p_queue => 'import')$$) AS worker_started;
CALL test_453_wait_for_running(ARRAY['import_job_process']);
SELECT pid AS worker_pid FROM pg_stat_activity WHERE application_name = 'worker' AND datname = current_database() \gset

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
SET LOCAL lock_timeout = '8s';
SELECT jsonb_path_query_array(public.reset(true, 'units') -> 'stopped_work', '$[*].command') AS stopped_commands;
COMMIT;

SELECT count(*) AS worker_session_left FROM pg_stat_activity WHERE pid = :worker_pid;
SELECT dblink_disconnect('worker');
SELECT * FROM test_453_register;
SELECT * FROM test_453_worker_state;

\echo "453.2 reset during a recalculation stops it, and the derive state is as on a fresh database"
-- 2000 units imported and committed, then the worker recalculates them.
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_453_derived', '2025-01-01', 'infinity', 'Test 453 (pprqev)', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_453_derived'),
    p_column_names => ARRAY['tax_ident', 'name']);
INSERT INTO public.import_453_derived_upload (tax_ident, name)
SELECT lpad(g::text, 9, '7'), 'Derived 453 ' || g FROM generate_series(1, 2000) AS g;
COMMIT;
CALL worker.process_tasks(p_queue => 'import');
SELECT state, imported_rows FROM public.import_job WHERE slug = 'import_453_derived';

SELECT dblink_connect('worker', 'dbname=' || current_database() || ' application_name=worker') AS worker_connected;
SELECT dblink_send_query('worker', $$CALL worker.process_tasks(p_queue => 'analytics')$$) AS worker_started;
CALL test_453_wait_for_running(ARRAY['statistical_unit_refresh_batch', 'derive_statistical_unit_facet_partition', 'derive_statistical_history_facet_delta_partition']);
SELECT pid AS worker_pid FROM pg_stat_activity WHERE application_name = 'worker' AND datname = current_database() \gset

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
SET LOCAL lock_timeout = '8s';
SELECT jsonb_path_query_array(public.reset(true, 'units') -> 'stopped_work', '$[*].command') AS stopped_commands;
COMMIT;

SELECT count(*) AS worker_session_left FROM pg_stat_activity WHERE pid = :worker_pid;
SELECT dblink_disconnect('worker');
SELECT * FROM test_453_register;
SELECT * FROM test_453_worker_state;

\echo "453.3 after the reset a new import runs to completion, and its facets match a full recount"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_453_after', '2025-01-01', 'infinity', 'Test 453 (pprqev)', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_453_after'),
    p_column_names => ARRAY['tax_ident', 'name']);
INSERT INTO public.import_453_after_upload (tax_ident, name)
SELECT lpad(g::text, 9, '8'), 'After 453 ' || g FROM generate_series(1, 300) AS g;
COMMIT;
CALL worker.process_tasks(p_queue => 'import');
CALL worker.process_tasks(p_queue => 'analytics');
SELECT state, imported_rows FROM public.import_job WHERE slug = 'import_453_after';
SELECT * FROM test_453_register;
SELECT * FROM test_453_worker_state;

CREATE TABLE test_453_facet_kept AS SELECT * FROM public.statistical_unit_facet;
SELECT worker.enqueue_derive_statistical_unit_all() IS NOT NULL AS recount_requested;
CALL worker.process_tasks(p_queue => 'analytics');
SELECT (SELECT count(*) FROM (SELECT * FROM test_453_facet_kept EXCEPT ALL SELECT * FROM public.statistical_unit_facet) AS d) AS facets_only_kept
     , (SELECT count(*) FROM (SELECT * FROM public.statistical_unit_facet EXCEPT ALL SELECT * FROM test_453_facet_kept) AS d) AS facets_only_recounted;
