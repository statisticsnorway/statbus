-- test-isolation: database-per-test
-- Part B replays the migration's down and up files, which commit schema changes; its own database keeps that away from other tests.
BEGIN;
\i test/setup.sql

\echo "Test 461: a job approved for its OK rows holds back its rows with a warning (yzga6e)."
\echo "A held-back row has action hold (the review's decision) and stays analysed (how far it got),"
\echo "with no error. state error is for rows with an error, so the error count and filter mean errors."

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- C01 has neither warning nor error, W01 and W02 are born before valid_from (a warning),
-- E01 has no valid_from (an error; a date in another form fails the whole job, vtz970).
CREATE TEMP TABLE test_461_file (valid_from text, valid_to text, tax_ident text, name text, birth_date text);
INSERT INTO test_461_file VALUES
    ('2023-05-07', 'infinity', '%s01', 'C01 OK', NULL),
    ('2023-05-07', 'infinity', '%s02', 'W01 Born earlier in the year of valid_from', '2023-03-01'),
    ('2023-05-07', 'infinity', '%s03', 'W02 Born earlier in the year of valid_from', '2023-02-01'),
    (NULL, 'infinity', '%s04', 'E01 Missing valid_from', NULL);

-- ═════════════════════════════════════════════════════════════════════════
-- Part A: a job approved for its OK rows.
-- ═════════════════════════════════════════════════════════════════════════
INSERT INTO public.import_job (definition_id, slug, description, edit_comment)
SELECT id, 'import_461_ok', 'Test 461 approved for OK rows', 'Test 461'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_461_ok_upload(valid_from, valid_to, tax_ident, name, birth_date)
SELECT valid_from, valid_to, format(tax_ident, '5740004'), name, birth_date FROM test_461_file;
CALL worker.process_tasks(p_queue => 'import');
UPDATE public.import_job SET state = 'approved', approved_rows = 'ok' WHERE slug = 'import_461_ok';
CALL worker.process_tasks(p_queue => 'import');

\echo "A1 C01 is processed, W01 and W02 are held back (analysed, hold, in no batch, warnings, no error), E01 is an error:"
SELECT name_raw, state, action, batch_seq IS NOT NULL AS has_batch_seq,
       COALESCE(errors, '{}'::jsonb) <> '{}'::jsonb AS has_error,
       COALESCE(warnings, '{}'::jsonb) <> '{}'::jsonb AS has_warning
FROM public.import_461_ok_data ORDER BY row_id;

\echo "A2 the rows in state error are exactly the rows with an error:"
SELECT state = 'error' AS state_error, COALESCE(errors, '{}'::jsonb) <> '{}'::jsonb AS has_error, count(*)
FROM public.import_461_ok_data GROUP BY 1, 2 ORDER BY 1, 2;

\echo "A3 the job finished; its error count is the rows with an error, its held-back count the rows on hold:"
SELECT j.state, j.imported_rows, j.error_count, j.held_back_warning_row_count, j.import_completed_pct,
       (SELECT count(*) FROM public.import_461_ok_data WHERE COALESCE(errors, '{}'::jsonb) <> '{}'::jsonb) AS rows_with_error,
       (SELECT count(*) FROM public.import_461_ok_data WHERE action = 'hold') AS rows_on_hold
FROM public.import_job AS j WHERE j.slug = 'import_461_ok';

\echo "A4 only C01 went in:"
SELECT name FROM public.legal_unit WHERE name IN (SELECT name FROM test_461_file) ORDER BY name;

\echo "A5 the job's progress counts the held-back rows as held back, not as analysed rows waiting:"
SELECT public.get_import_job_progress(id)->'row_states' AS row_states FROM public.import_job WHERE slug = 'import_461_ok';

-- ═════════════════════════════════════════════════════════════════════════
-- Part B: rows held back by the released code (action skip, state error) read as held back after the upgrade.
-- ═════════════════════════════════════════════════════════════════════════
COMMIT;
\o /dev/null
\set ECHO none
\i migrations/20261203101908_review_holds_back_warning_rows_with_action_hold.down.sql
\set ECHO all
\o
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
INSERT INTO public.import_job (definition_id, slug, description, edit_comment)
SELECT id, 'import_461_old', 'Test 461 held back by the released code', 'Test 461'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_461_old_upload(valid_from, valid_to, tax_ident, name, birth_date)
SELECT valid_from, valid_to, format(tax_ident, '5740005'), name || ' old', birth_date FROM test_461_file;
CALL worker.process_tasks(p_queue => 'import');
UPDATE public.import_job SET state = 'approved', approved_rows = 'ok' WHERE slug = 'import_461_old';
CALL worker.process_tasks(p_queue => 'import');

\echo "B1 the down migration turned Part A's held-back rows back into the released form, as the released code held back the new job's:"
SELECT 'import_461_ok' AS job, name_raw, state, action, batch_seq FROM public.import_461_ok_data
UNION ALL
SELECT 'import_461_old', name_raw, state, action, batch_seq FROM public.import_461_old_data
ORDER BY 1, 2;
COMMIT;

\o /dev/null
\set ECHO none
\i migrations/20261203101908_review_holds_back_warning_rows_with_action_hold.up.sql
\set ECHO all
\o
BEGIN;

\echo "B2 after the upgrade both jobs' warning rows are on hold, analysed, in no batch, without error:"
SELECT 'import_461_ok' AS job, name_raw, state, action, batch_seq,
       COALESCE(errors, '{}'::jsonb) <> '{}'::jsonb AS has_error FROM public.import_461_ok_data
UNION ALL
SELECT 'import_461_old', name_raw, state, action, batch_seq,
       COALESCE(errors, '{}'::jsonb) <> '{}'::jsonb FROM public.import_461_old_data
ORDER BY 1, 2;

\echo "B3 both jobs: the held-back count equals the rows on hold, the error count the rows with an error:"
SELECT j.slug, j.state, j.error_count, j.held_back_warning_row_count, j.import_completed_pct
FROM public.import_job AS j WHERE j.slug IN ('import_461_ok', 'import_461_old') ORDER BY j.slug;

ROLLBACK;
