BEGIN;

\i test/setup.sql

-- 4ecmkz: a file may carry its own valid_from and valid_to while its job takes its period from the
-- time frame (a job_provided definition): those columns, like any column the definition does not
-- read, are kept in the upload table and never written (public.import_job_accept_upload_columns).
-- The job's data table already has valid_from_raw and valid_to_raw, filled from the job.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_437', '2026-01-01', 'infinity', 'Test 437', 'never'
  FROM public.import_definition WHERE slug = 'establishment_for_lu_job_provided';

\echo "437.1 the header with valid_from, valid_to and an unknown column is accepted; the unknown ones are added"
SELECT public.import_job_accept_upload_columns(
           (SELECT id FROM public.import_job WHERE slug = 'import_437'),
           ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'valid_from', 'valid_to', 'my_notes']
       ) AS kept;

\echo "437.2 the upload table has every column of the file; the data table has each one once"
SELECT column_name FROM information_schema.columns
 WHERE table_schema = 'public' AND table_name = 'import_437_upload'
   AND column_name IN ('valid_from', 'valid_to', 'my_notes') ORDER BY column_name;
SELECT column_name, count(*) FROM information_schema.columns
 WHERE table_schema = 'public' AND table_name = 'import_437_data'
   AND column_name IN ('valid_from_raw', 'valid_to_raw', 'my_notes_raw') GROUP BY column_name ORDER BY column_name;

\echo "437.3 a row uploads, and the job's dates are the job's, not the file's"
UPDATE public.import_job SET upload_columns = ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'valid_from', 'valid_to', 'my_notes']
 WHERE slug = 'import_437';
INSERT INTO public.import_437_upload (tax_ident, legal_unit_tax_ident, name, valid_from, valid_to, my_notes)
VALUES ('437000001', '437000000', 'Shop', '2020-05-05', '2020-12-31', 'checked');
SELECT state, total_rows FROM public.import_job WHERE slug = 'import_437';
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT valid_from_raw, valid_to_raw, my_notes_raw FROM public.import_437_data;

ROLLBACK;
