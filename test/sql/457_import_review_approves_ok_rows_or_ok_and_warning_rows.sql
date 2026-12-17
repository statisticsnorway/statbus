BEGIN;
\i test/setup.sql

\echo "Test 457: a job in review is approved for its OK rows only, or for its OK and warning rows."
\echo "OK rows only: rows with a warning are held back (action hold, state analysed, no error, warnings kept);"
\echo "OK and warning rows: both go in. Rows with an error go in under neither. The job records who chose which."

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- One file for both jobs: C01 has no warning or error, W01 is born before valid_from (a warning),
-- E01 has no valid_from (an error; a date in another form fails the whole job, vtz970). A job at waiting_for_review holds the import queue,
-- so each job is approved and runs to the end before the next starts.
CREATE TEMP TABLE test_457_file (valid_from text, valid_to text, tax_ident text, name text, birth_date text) ON COMMIT DROP;
INSERT INTO test_457_file VALUES
    ('2023-05-07', 'infinity', '%s01', 'C01 OK', NULL),
    ('2023-05-07', 'infinity', '%s02', 'W01 Born earlier in the year of valid_from', '2023-03-01'),
    (NULL, 'infinity', '%s03', 'E01 Missing valid_from', NULL);

INSERT INTO public.import_job (definition_id, slug, description, edit_comment)
SELECT id, v.slug, 'Test 457 ' || v.slug, 'Test 457'
FROM public.import_definition AS d
CROSS JOIN (VALUES ('import_457_ok'), ('import_457_ok_and_warning')) AS v(slug)
WHERE d.slug = 'legal_unit_source_dates';

INSERT INTO public.import_457_ok_upload(valid_from, valid_to, tax_ident, name, birth_date)
SELECT valid_from, valid_to, format(tax_ident, '5730004'), name, birth_date FROM test_457_file;

\echo "The job stops for review; its review offers OK rows and OK and warning rows:"
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count, warning_count FROM public.import_job WHERE slug = 'import_457_ok';
SELECT name_raw, state, action, errors <> '{}'::jsonb AS has_error, warnings <> '{}'::jsonb AS has_warning
FROM public.import_457_ok_data ORDER BY row_id;

\echo "Approved for its OK rows: C01 goes in, W01 is held back with its warning, E01 stays an error:"
UPDATE public.import_job SET state = 'approved', approved_rows = 'ok' WHERE slug = 'import_457_ok';
CALL worker.process_tasks(p_queue => 'import');
SELECT j.slug, j.state, j.approved_rows, u.email AS approved_by, j.imported_rows, j.error_count, j.held_back_warning_row_count, j.import_completed_pct
FROM public.import_job AS j LEFT JOIN auth.user AS u ON u.id = j.approved_by_user_id
WHERE j.slug = 'import_457_ok';
SELECT name_raw, state, action, errors <> '{}'::jsonb AS has_error, warnings <> '{}'::jsonb AS has_warning
FROM public.import_457_ok_data ORDER BY row_id;
SELECT name FROM public.legal_unit WHERE name IN (SELECT name FROM test_457_file) ORDER BY name;

\echo "Approved for its OK and warning rows: C01 and W01 go in, E01 stays an error:"
INSERT INTO public.import_457_ok_and_warning_upload(valid_from, valid_to, tax_ident, name, birth_date)
SELECT valid_from, valid_to, format(tax_ident, '5730005'), name || ' again', birth_date FROM test_457_file;
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state FROM public.import_job WHERE slug = 'import_457_ok_and_warning';
UPDATE public.import_job SET state = 'approved', approved_rows = 'ok_and_warning' WHERE slug = 'import_457_ok_and_warning';
CALL worker.process_tasks(p_queue => 'import');
SELECT j.slug, j.state, j.approved_rows, u.email AS approved_by, j.imported_rows, j.error_count, j.held_back_warning_row_count, j.import_completed_pct
FROM public.import_job AS j LEFT JOIN auth.user AS u ON u.id = j.approved_by_user_id
WHERE j.slug = 'import_457_ok_and_warning';
SELECT name_raw, state, action, errors <> '{}'::jsonb AS has_error, warnings <> '{}'::jsonb AS has_warning
FROM public.import_457_ok_and_warning_data ORDER BY row_id;
SELECT name FROM public.legal_unit WHERE name IN (SELECT name || ' again' FROM test_457_file) ORDER BY name;

ROLLBACK;
