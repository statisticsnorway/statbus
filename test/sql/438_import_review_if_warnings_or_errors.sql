-- test-isolation: database-per-test
-- Part A replays the migration's down and up files, which commit schema changes; its own database keeps that away from other tests.
\i test/setup.sql

\echo "Test 438: an import job's review mode (public.import_review_mode) decides whether it stops at waiting_for_review."
\echo "if_warnings_or_errors (the default) stops when analysis finds warnings or errors, if_errors only for errors,"
\echo "always for every job, never for none. Existing jobs keep the meaning of the boolean they had."

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- ═════════════════════════════════════════════════════════════════════════
-- Part A: jobs written while review was boolean keep their meaning.
-- ═════════════════════════════════════════════════════════════════════════
-- Functions written after this migration take the type as an argument (for example
-- public.import_job_clone_settings); the down file drops the type, so they are set aside first and
-- created again, as they are, once the up file has made the type again.
CREATE TABLE public.test_438_review_mode_functions AS
SELECT p.oid::regprocedure::text AS signature, pg_get_functiondef(p.oid) AS definition
  FROM pg_proc AS p
 WHERE 'public.import_review_mode'::regtype = ANY (p.proargtypes::regtype[]);
DO $$
DECLARE f record;
BEGIN
    FOR f IN SELECT signature FROM public.test_438_review_mode_functions LOOP
        EXECUTE format('DROP FUNCTION %s', f.signature);
    END LOOP;
END $$;
\o /dev/null
-- 20261202012538 also redefines admin.import_job_process, so it is rolled back first and replayed after.
\set ECHO none
\i migrations/20261202012538_import_job_writes_as_its_user_s_role.down.sql
\set ECHO all
\i migrations/20261201155127_import_review_mode_if_warnings_or_errors.down.sql
\o
-- The migration file ends its own transaction, and with it the test user of setup.
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');

INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT d.id, v.slug, 'Test 438 boolean review', 'Test 438', v.review
FROM public.import_definition AS d
CROSS JOIN (VALUES ('import_438_old_null', NULL::boolean), ('import_438_old_true', true), ('import_438_old_false', false)) AS v(slug, review)
WHERE d.slug = 'legal_unit_source_dates';
COMMIT;
RESET ROLE;

\o /dev/null
\i migrations/20261201155127_import_review_mode_if_warnings_or_errors.up.sql
\set ECHO none
\i migrations/20261202012538_import_job_writes_as_its_user_s_role.up.sql
\set ECHO all
\o
DO $$
DECLARE f record;
BEGIN
    FOR f IN SELECT definition FROM public.test_438_review_mode_functions LOOP
        EXECUTE f.definition;
    END LOOP;
END $$;
DROP TABLE public.test_438_review_mode_functions;

\echo "A1 NULL (review if errors) becomes if_errors, true always, false never:"
SELECT slug, review FROM public.import_job WHERE slug LIKE 'import_438_old_%' ORDER BY slug;

\echo "A2 the column defaults to if_warnings_or_errors and has no NULL:"
SELECT column_default, is_nullable, udt_name
FROM information_schema.columns
WHERE table_schema = 'public' AND table_name = 'import_job' AND column_name = 'review';

DELETE FROM public.import_job WHERE slug LIKE 'import_438_old_%';

-- ═════════════════════════════════════════════════════════════════════════
-- Part B: the decision after analysis. A job at waiting_for_review holds the import queue,
-- so each job runs alone and is removed after its check.
-- The file of test 369 gives rows that import with warnings and no errors;
-- an unreadable valid_from gives an error.
-- ═════════════════════════════════════════════════════════════════════════
-- The migration files end their own transaction, and with it the test user of setup; Part B opens a new one.
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');

\echo "B1 a job created without a review mode gets if_warnings_or_errors and stops for warnings only:"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment)
SELECT id, 'import_438_default_warnings', 'Test 438 default mode, warnings only', 'Test 438'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
\copy public.import_438_default_warnings_upload(valid_from,valid_to,tax_ident,name,birth_date,death_date) FROM 'test/data/580_birth_before_valid_from_legal_units.csv' WITH (FORMAT csv, DELIMITER ',', QUOTE '"', HEADER true);
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, review, state, error_count, warning_count > 0 AS has_warnings
FROM public.import_job WHERE slug = 'import_438_default_warnings';
DELETE FROM public.import_job WHERE slug = 'import_438_default_warnings';

\echo "B2 if_warnings_or_errors stops for an error:"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_438_woe_error', 'Test 438 if_warnings_or_errors, an error', 'Test 438', 'if_warnings_or_errors'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_438_woe_error_upload(valid_from, valid_to, tax_ident, name)
VALUES ('2023-01-01', 'infinity', '573000101', 'E01 Valid'),
       ('not a date', 'infinity', '573000102', 'E02 Unreadable valid_from');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, review, state, error_count, warning_count > 0 AS has_warnings
FROM public.import_job WHERE slug = 'import_438_woe_error';
DELETE FROM public.import_job WHERE slug = 'import_438_woe_error';

\echo "B3 if_warnings_or_errors with a file without warnings or errors proceeds to finished:"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_438_woe_clean', 'Test 438 if_warnings_or_errors, clean file', 'Test 438', 'if_warnings_or_errors'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_438_woe_clean_upload(valid_from, valid_to, tax_ident, name)
VALUES ('2023-01-01', 'infinity', '573000201', 'C01 Clean');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, review, state, error_count, warning_count > 0 AS has_warnings
FROM public.import_job WHERE slug = 'import_438_woe_clean';

\echo "B4 if_errors proceeds to finished with warnings only:"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_438_if_errors_warnings', 'Test 438 if_errors, warnings only', 'Test 438', 'if_errors'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
\copy public.import_438_if_errors_warnings_upload(valid_from,valid_to,tax_ident,name,birth_date,death_date) FROM 'test/data/580_birth_before_valid_from_legal_units.csv' WITH (FORMAT csv, DELIMITER ',', QUOTE '"', HEADER true);
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, review, state, error_count, warning_count > 0 AS has_warnings
FROM public.import_job WHERE slug = 'import_438_if_errors_warnings';

ROLLBACK;
