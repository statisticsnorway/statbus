\i test/setup.sql

\echo "Test 480: public.import_job_analyse_again analyses all rows of a job again, in place, after the system"
\echo "was fixed. The result equals that of a fresh job with the same rows and settings. It is allowed after"
\echo "analysis and before approval (waiting_for_review, or analysis failed), refused after. It takes the definition as it is now."

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- Two rows name sector codes the system does not know yet, one a known code, and one 'UNKNOWN', which
-- the definition does not yet read as an empty cell: three warnings.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_480_first', 'Test 480 first analysis', 'Test 480', 'always'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_480_first_upload(valid_from, valid_to, tax_ident, name, sector_code)
VALUES ('2023-01-01', 'infinity', '580000001', 'A01 Unknown sector', '9998'),
       ('2023-01-01', 'infinity', '580000002', 'A02 Unknown sector', '9999'),
       ('2023-01-01', 'infinity', '580000003', 'A03 Known sector', (SELECT code FROM public.sector WHERE enabled AND code IS NOT NULL ORDER BY code LIMIT 1)),
       ('2023-01-01', 'infinity', '580000004', 'A04 Sector the file marks as not given', 'UNKNOWN');
CALL worker.process_tasks(p_queue => 'import');

\echo "1 the first analysis waits for review with a warning on each unknown sector:"
SELECT state, total_rows, error_count, warning_count FROM public.import_job WHERE slug = 'import_480_first';
SELECT row_id, state, action, warnings ?| ARRAY['sector_code_raw'] AS sector_warning
  FROM public.import_480_first_data ORDER BY row_id;

\echo "2 the system is fixed: the two sector codes now exist, and the definition reads UNKNOWN as empty."
INSERT INTO public.sector (path, name, custom, enabled)
VALUES ('9998', 'Test 480 sector 9998', true, true), ('9999', 'Test 480 sector 9999', true, true);
-- A shipped definition is changed by a migration, as postgres (admin.shipped_row_guard).
RESET ROLE;
UPDATE public.import_definition SET import_as_null = import_as_null || ARRAY['UNKNOWN']
 WHERE slug = 'legal_unit_source_dates';
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT valid FROM public.import_definition WHERE slug = 'legal_unit_source_dates';

\echo "3 analyse again: the job goes back to the start of analysis, its counters and rows reset:"
SELECT state, error_count, warning_count, completed_analysis_steps_weighted, analysis_start_at,
       analysis_stop_at, error
  FROM public.import_job_analyse_again((SELECT id FROM public.import_job WHERE slug = 'import_480_first'));
CALL worker.process_tasks(p_queue => 'import');

\echo "4 the second analysis finds the fixed sectors and reads UNKNOWN as empty, no warnings:"
SELECT state, total_rows, error_count, warning_count FROM public.import_job WHERE slug = 'import_480_first';
SELECT row_id, state, action, warnings ?| ARRAY['sector_code_raw'] AS sector_warning, sector_id IS NOT NULL AS has_sector, sector_code_raw
  FROM public.import_480_first_data ORDER BY row_id;

-- What the analysis left, kept before the first job ends its review so the fresh job runs.
CREATE TEMP TABLE test_480_again_rows AS SELECT * FROM public.import_480_first_data;
CREATE TEMP TABLE test_480_again_job AS
SELECT state, total_rows, error_count, warning_count, empty_cells_cleared_count,
       total_analysis_steps_weighted, completed_analysis_steps_weighted, analysis_completed_pct
  FROM public.import_job WHERE slug = 'import_480_first';
-- A job in review holds every later job, so the first ends its review before the fresh job, a
-- duplicate with the same settings and rows, is made and analysed.
SELECT state FROM public.import_job_stop((SELECT id FROM public.import_job WHERE slug = 'import_480_first'));
SELECT slug FROM public.import_job_clone_settings_and_upload(
    (SELECT id FROM public.import_job WHERE slug = 'import_480_first'), 'import_480_fresh');
CALL worker.process_tasks(p_queue => 'import');

\echo "5 the job analysed again equals the fresh job, row by row (no row differs either way; edit_at says when a row was analysed):"
SELECT state, total_rows, error_count, warning_count FROM public.import_job WHERE slug = 'import_480_fresh';
SELECT 'only analysed again' AS side, to_jsonb(a) - 'batch_seq' - 'edit_at' AS row
  FROM test_480_again_rows AS a
EXCEPT ALL
SELECT 'only analysed again', to_jsonb(f) - 'batch_seq' - 'edit_at' FROM public.import_480_fresh_data AS f
UNION ALL
(SELECT 'only fresh', to_jsonb(f) - 'batch_seq' - 'edit_at' FROM public.import_480_fresh_data AS f
 EXCEPT ALL
 SELECT 'only fresh', to_jsonb(a) - 'batch_seq' - 'edit_at' FROM test_480_again_rows AS a);
SELECT (SELECT to_jsonb(a) FROM test_480_again_job AS a)
     = (SELECT to_jsonb(f) FROM (
          SELECT state, total_rows, error_count, warning_count, empty_cells_cleared_count,
                 total_analysis_steps_weighted, completed_analysis_steps_weighted, analysis_completed_pct
            FROM public.import_job WHERE slug = 'import_480_fresh') AS f) AS job_counters_equal;

\echo "6 analyse again is refused once the review ended or processing began: approved, processing,"
\echo "finished (even with nothing processed), rejected, cancelled, a failure while processing; and while"
\echo "the job is still before or in analysis:"
SELECT state FROM public.import_job_stop((SELECT id FROM public.import_job WHERE slug = 'import_480_fresh'));
CREATE TEMP TABLE test_480_case (label text, state public.import_job_state, processing_started boolean);
INSERT INTO test_480_case VALUES
  ('approved', 'approved', false), ('processing_data', 'processing_data', true),
  ('finished, nothing processed', 'finished', false), ('finished, processed', 'finished', true),
  ('rejected', 'rejected', false), ('stopped', 'stopped', false),
  ('failed while processing', 'failed', true), ('analysing_data', 'analysing_data', false),
  ('waiting_for_upload', 'waiting_for_upload', false);
DO $$
DECLARE
    c record;
BEGIN
    FOR c IN SELECT * FROM test_480_case LOOP
        UPDATE public.import_job
           SET state = c.state,
               processing_start_at = CASE WHEN c.processing_started THEN now() END,
               error = CASE WHEN c.state = 'failed' THEN '{"error": "Test 480"}' END,
               stopped_at = CASE WHEN c.state = 'stopped' THEN now() END
         WHERE slug = 'import_480_first';
        BEGIN
            PERFORM public.import_job_analyse_again((SELECT id FROM public.import_job WHERE slug = 'import_480_first'));
            RAISE NOTICE '%: allowed', c.label;
        EXCEPTION WHEN check_violation THEN
            RAISE NOTICE '%: refused: %', c.label, SQLERRM;
        END;
    END LOOP;
END $$;

\echo "7 a job whose analysis failed (state failed, nothing processed) may be analysed again:"
UPDATE public.import_job SET state = 'failed', processing_start_at = NULL, stopped_at = NULL, changes_approved_at = NULL,
       error = '{"error": "Test 480 analysis failure"}'
 WHERE slug = 'import_480_first';
SELECT state, error FROM public.import_job_analyse_again((SELECT id FROM public.import_job WHERE slug = 'import_480_first'));

\echo "8 a definition no longer valid refuses analyse again, as it refuses a new job:"
UPDATE public.import_job SET state = 'waiting_for_review', error = NULL WHERE slug = 'import_480_first';
-- The refusal aborts the transaction; the savepoint takes the broken definition back after it.
SAVEPOINT test_480_broken_definition;
RESET ROLE;
UPDATE public.import_definition SET valid = false, validation_error = 'Test 480 broken'
 WHERE slug = 'legal_unit_source_dates';
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT public.import_job_analyse_again((SELECT id FROM public.import_job WHERE slug = 'import_480_first'));
ROLLBACK TO SAVEPOINT test_480_broken_definition;

\echo "9 an all-green job (review always, no errors or warnings) waiting for review is analysed again and"
\echo "waits for review again, nothing processed:"
-- The jobs above are removed: a job waiting for review holds every later job.
DELETE FROM public.import_job WHERE slug IN ('import_480_first', 'import_480_fresh');
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_480_green', 'Test 480 all green', 'Test 480', 'always'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_480_green_upload(valid_from, valid_to, tax_ident, name)
VALUES ('2023-01-01', 'infinity', '580000011', 'G01 Green');
CALL worker.process_tasks(p_queue => 'import');
SELECT state, error_count, warning_count, processing_start_at IS NULL AS nothing_processed
  FROM public.import_job WHERE slug = 'import_480_green';
SELECT state FROM public.import_job_analyse_again((SELECT id FROM public.import_job WHERE slug = 'import_480_green'));
CALL worker.process_tasks(p_queue => 'import');
SELECT state, error_count, warning_count, processing_start_at IS NULL AS nothing_processed,
       analysis_stop_at IS NOT NULL AS analysed
  FROM public.import_job WHERE slug = 'import_480_green';
SELECT row_id, state, action FROM public.import_480_green_data ORDER BY row_id;

ROLLBACK;
