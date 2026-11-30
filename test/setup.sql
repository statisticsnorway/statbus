\echo -- test/setup.sql output suppressed for cleaner test output
\set ECHO none
\o /dev/null
-- While the datestyle is set for the database, the pg_regress tool sets the MDY format
-- to ensure consistent date formatting, so we must manually override this
SET datestyle TO 'ISO, DMY';

-- Pin the derivation/query wall-clock to a fixed date so date-sensitive output is
-- deterministic across calendar time (otherwise statistical_history year-month buckets
-- cross a new month and current-year labels cross Jan 1, re-drifting baselines). Read via
-- the app.current_date GUC by get_statistical_history_periods, timesegments_years(_def/refresh),
-- relative_period_with_time, time_context, power_group_active (migration 20260602070530).
-- Unset in production -> those fall back to current_date (no behavior change). is_local=false
-- so it survives any internal commit in worker.process_tasks. 2026-05-24 = the vintage these
-- baselines were generated at (commit 1939ef11a).
SELECT set_config('app.current_date', '2026-05-24', false);

-- Enable person_ident for tests — production default is disabled (no workflow yet),
-- but existing tests expect person_ident columns to exist in import definitions.
-- Suppress NOTICE messages from index rebuild + definition sync to avoid polluting test output.
SET client_min_messages TO WARNING;
UPDATE public.external_ident_type SET enabled = true WHERE code = 'person_ident';
CALL import.synchronize_default_definitions_all_steps();
RESET client_min_messages;

-- Reset unit sequences for deterministic IDs across test runs.
-- nextval() is non-transactional (advances survive ROLLBACK), so shared tests
-- that run sequentially on the same database see accumulated sequence values.
-- ALTER SEQUENCE RESTART is transactional (reverted on ROLLBACK), so this gives
-- each test deterministic unit_ids without affecting subsequent tests.
ALTER SEQUENCE public.enterprise_id_seq RESTART WITH 1;
ALTER SEQUENCE public.legal_unit_id_seq RESTART WITH 1;
ALTER SEQUENCE public.establishment_id_seq RESTART WITH 1;

-- Canonical worker.tasks baseline: clean slate + freshly-seeded maint pair.
-- Tests get predictable maint at ids 1, 2; subsequent inserts at id=3+.
-- Same shape as a fresh production install. The historical id-7 collision
-- from accumulated completed maint rows (migration 20260422161000 seeds
-- pending stubs on every install; the worker transitions them to completed
-- and re-enqueues at later sequence values) is gone because we DELETE
-- everything and re-enqueue from scratch — selective filters that tried
-- to preserve maint rows missed completed rows that survived both
-- `state='pending'` and `command IN (...)` predicates.
DELETE FROM worker.tasks WHERE true; -- every task: the clean slate described above
ALTER SEQUENCE worker.tasks_id_seq RESTART WITH 1;
SELECT worker.enqueue_task_cleanup();         -- INSERTs at id=1 (no conflict, fresh table)
SELECT worker.enqueue_import_job_cleanup();   -- INSERTs at id=2 (no conflict, fresh table)
-- Sequence is now at 3 implicitly; test inserts continue from there.

\if :{?DEBUG}
SET client_min_messages TO debug1;
\else
SET client_min_messages TO NOTICE;
\endif

-- Create temporary function to execute queries as system user
CREATE OR REPLACE FUNCTION test.sudo_exec(
    sql text,
    OUT results jsonb
) RETURNS jsonb
SECURITY DEFINER LANGUAGE plpgsql AS $sudo_exec$
DECLARE
    result_rows jsonb;
BEGIN
    -- Check if the SQL starts with common DDL keywords
    IF sql ~* '^\s*(CREATE|DROP|ALTER|TRUNCATE|GRANT|REVOKE|ANALYZE)' THEN
        -- For DDL statements, execute directly
        EXECUTE sql;
        results := '[]'::jsonb;
    ELSE
        -- For DML/queries, wrap in a SELECT to capture results
        EXECUTE format('
            SELECT COALESCE(
                jsonb_agg(row_to_json(t)),
                ''[]''::jsonb
            )
            FROM (%s) t',
            sql
        ) INTO result_rows;
        results := result_rows;
    END IF;
END;
$sudo_exec$;

-- Grant execute to public since this is for testing
GRANT EXECUTE ON FUNCTION test.sudo_exec(text) TO PUBLIC;

-- Normalize EVERY column-owned sequence BY DERIVATION FROM THE DATA — never
-- RESTART. STATBUS-315 measured this exact drift narrowly (auth.user's id
-- sequence only, via a bespoke setval here); STATBUS-316 generalizes it into
-- one shared procedure every restore path AND this file now call, so the
-- fix can never drift into two mechanisms that disagree. See
-- public.normalize_all_sequences() (migration 20260829114700) for the full
-- rationale (pg_depend-derived, bidirectional, idempotent, unowned
-- sequences reported not guessed at).
--
-- WHY THIS FILE NEEDS IT AT ALL: rollback restores ROWS, never SEQUENCES —
-- nextval() is non-transactional, so a value consumed by an INSERT that
-- later rolls back is burned, not returned. Most test files open BEGIN;
-- BEFORE `\i test/setup.sql`, so the users created below are rolled back
-- when the file ends; the rows vanish, the burned ids do not come back.
-- Shared tests run sequentially on one database, so a targeted run and a
-- full replay disagree on which ids the fixture users land on — unless
-- every sequence is normalized back to the data on each setup, as here.
--
-- client_min_messages keeps this call quiet. Since STATBUS-467 the
-- procedure's unowned-sequence skip report is raised at DEBUG (by-design
-- behaviour, not a warning), so it is already invisible at default
-- verbosity; the SET stays so any other notice the call might raise does
-- not leak either. The skip report is pinned in exactly one test
-- (127_statbus_316_normalize_all_sequences, which sets
-- client_min_messages=debug around its own CALLs to assert it). Left
-- unquieted here, it would leak into every one of the ~90 shared tests'
-- expected output — turning all of them into accidental pins on the
-- current unowned set, so a future new unowned sequence would redden the
-- whole suite instead of just 127, and every future bless would carry
-- infrastructure noise unrelated to what that test is about.
SET client_min_messages TO warning;
CALL public.normalize_all_sequences();
RESET client_min_messages;

-- Add users for testing purposes
SELECT * FROM public.user_create(p_display_name => 'Test Admin', p_email => 'test.admin@statbus.org', p_statbus_role => 'admin_user'::statbus_role, p_password => 'Admin#123!');
SELECT * FROM public.user_create(p_display_name => 'Test Regular', p_email => 'test.regular@statbus.org', p_statbus_role => 'regular_user'::statbus_role, p_password => 'Regular#123!');
SELECT * FROM public.user_create(p_display_name => 'Test Restricted', p_email => 'test.restricted@statbus.org', p_statbus_role => 'restricted_user'::statbus_role, p_password => 'Restricted#123!');

CREATE OR REPLACE PROCEDURE test.remove_pg_temp_for_tx_user_switch(p_keep_tables text[] DEFAULT '{}')
LANGUAGE plpgsql
AS $remove_pg_temp_for_tx_user_switch$
DECLARE
    rec record;
    v_found_count integer := 0;
BEGIN
    RAISE DEBUG 'Running test.remove_pg_temp_for_tx_user_switch(p_keep_tables => %)...', p_keep_tables;
    -- Remove temporary cache tables used by import, as we switch user inside the *same* transaction,
    -- and the new user can not modify tables owned by the previous import.
    -- This generic loop cleans up all tables and views in the pg_temp schema, except those specified to keep.
    FOR rec IN
        SELECT
            c.relname,
            c.relkind
        FROM pg_catalog.pg_class AS c
        LEFT JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE c.relkind IN ('r', 'p', 'v', 'm') AND n.oid = pg_my_temp_schema() -- r=table, p=partitioned, v=view, m=materialized
          AND c.relname <> ALL(p_keep_tables)
          AND c.relowner = (SELECT usesysid FROM pg_user WHERE usename = current_user) -- Skip tables owned by other users (e.g. created by SECURITY DEFINER functions)
    LOOP
        v_found_count := v_found_count + 1;
        IF rec.relkind IN ('r', 'p', 'm') THEN
            RAISE DEBUG '  -> Dropping temp TABLE %', rec.relname;
            EXECUTE format('DROP TABLE IF EXISTS pg_temp.%I CASCADE', rec.relname);
        ELSIF rec.relkind = 'v' THEN
            RAISE DEBUG '  -> Dropping temp VIEW %', rec.relname;
            EXECUTE format('DROP VIEW IF EXISTS pg_temp.%I CASCADE', rec.relname);
        END IF;
    END LOOP;

    RAISE DEBUG '...finished test.remove_pg_temp_for_tx_user_switch(). Found and dropped % objects.', v_found_count;

    -- This procedure is part of the sql_saga extension and has its own cleanup logic.
    -- While the loop above handles tables/views, this call ensures any other temporary
    -- objects it creates are also cleaned up.
    CALL sql_saga.temporal_merge_drop_temp_tables();
END;
$remove_pg_temp_for_tx_user_switch$;

-- Tests only: a job created in a test states that its file carries every source column of its
-- definition (public.import_job_accept_upload_columns), as the browser does for a file with every
-- column. Production has no such default: a job states its file's columns before its rows. A test
-- of a smaller file states its own header, which replaces this one while no row has arrived. The
-- trigger runs after import_job_generate (AFTER triggers fire by name), which makes the upload table.
CREATE OR REPLACE FUNCTION test.import_job_upload_columns_default() RETURNS trigger
LANGUAGE plpgsql AS $test_import_job_upload_columns_default$
BEGIN
    -- A test of the production path sets test.upload_columns_default = 'off' for its job.
    IF current_setting('test.upload_columns_default', true) IS NOT DISTINCT FROM 'off' THEN
        RETURN NULL;
    END IF;
    PERFORM public.import_job_accept_upload_columns(
        p_job_id => NEW.id,
        p_column_names => ARRAY(
            SELECT sc->>'column_name'
              FROM jsonb_array_elements(NEW.definition_snapshot->'import_source_column_list') AS sc
             ORDER BY (sc->>'priority')::integer));
    RETURN NULL;
END;
$test_import_job_upload_columns_default$;
CREATE OR REPLACE TRIGGER test_import_job_upload_columns_default
    AFTER INSERT ON public.import_job
    FOR EACH ROW EXECUTE FUNCTION test.import_job_upload_columns_default();
\o
\set ECHO all
\echo -- test/setup.sql done, test output follows
