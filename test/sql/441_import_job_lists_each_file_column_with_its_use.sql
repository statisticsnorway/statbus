BEGIN;

\i test/setup.sql

-- dbmsxy item 9: the upload table is the file as it is; the data table is what the job uses. The job's
-- column list (public.import_job_column) records each column of the file once, when the upload states
-- its header, with its use: used (into a data column), ignored (by the definition, on purpose),
-- unknown (to the definition, with a known cause when there is one) or filled_by_job (the job fills
-- that value itself, e.g. the dates of a job dated by its time frame). Prepare copies only used columns.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- A statistical variable disabled after the file was made: the definition no longer knows its column.
-- (Disabling it regenerates the definitions' columns, so it comes before the column added below.)
SET client_min_messages = warning;
UPDATE public.stat_definition SET enabled = false WHERE code = 'employees';
RESET client_min_messages;

-- The definition names a column it ignores on purpose, as BRREG's definitions do.
-- The shipped definition is configured as a migration would (postgres): admin.shipped_row_guard keeps users to enabled.
RESET ROLE;
WITH d AS (SELECT id FROM public.import_definition WHERE slug = 'establishment_for_lu_job_provided'),
     sc AS (INSERT INTO public.import_source_column (definition_id, column_name, priority)
            SELECT d.id, 'remarks', 999 FROM d RETURNING id, definition_id)
INSERT INTO public.import_mapping (definition_id, source_column_id, is_ignored)
SELECT sc.definition_id, sc.id, true FROM sc;
CALL test.set_user_from_email('test.admin@statbus.org');

-- The legal unit the establishment belongs to.
INSERT INTO public.import_job (definition_id, slug, time_frame_ident, edit_comment, review)
SELECT id, 'import_441_lu', 'live', 'Test 441 legal unit', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS legal_unit_columns FROM public.import_job_accept_upload_columns(
           p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_441_lu'),
           p_column_names => ARRAY['tax_ident', 'name']);
INSERT INTO public.import_441_lu_upload (tax_ident, name) VALUES ('441000000', 'Owner');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT state, imported_rows FROM public.import_job WHERE slug = 'import_441_lu';

INSERT INTO public.import_job (definition_id, slug, time_frame_ident, edit_comment, review)
SELECT id, 'import_441', 'live', 'Test 441', 'never'
  FROM public.import_definition WHERE slug = 'establishment_for_lu_job_provided';

\echo "441.1 a header stated before the rows replaces one stated earlier"
SELECT count(*) AS columns_of_a_first_header
  FROM public.import_job_accept_upload_columns(
           p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_441'),
           p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'an_earlier_column']);

\echo "441.2 the upload states the file's header; the job lists each column once, in file order, with its use"
SELECT ordinal, column_name, use, data_column, reason
  FROM public.import_job_accept_upload_columns(
           p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_441'),
           p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'remarks', 'valid_from',
                                   'valid_to', 'employees', 'my_notes']);
SELECT jc.ordinal, jc.column_name, jc.use
  FROM public.import_job_column AS jc
  JOIN public.import_job AS j ON j.id = jc.job_id
 WHERE j.slug = 'import_441'
 ORDER BY jc.ordinal;

\echo "441.3 the upload table has every column of this file, and not the earlier header's own column"
SELECT array_agg(c.column_name::text ORDER BY c.column_name) AS upload_table_has
  FROM information_schema.columns AS c
 WHERE c.table_schema = 'public' AND c.table_name = 'import_441_upload'
   AND c.column_name IN ('remarks', 'valid_from', 'valid_to', 'employees', 'my_notes', 'an_earlier_column');

\echo "441.4 the data table has no column for a file column the job does not use; it has the job's own dates"
SELECT array_agg(c.column_name::text ORDER BY c.column_name) AS data_table_has
  FROM information_schema.columns AS c
 WHERE c.table_schema = 'public' AND c.table_name = 'import_441_data'
   AND c.column_name IN ('remarks_raw', 'valid_from_raw', 'valid_to_raw', 'employees_raw', 'my_notes_raw');

\echo "441.5 a row goes in and is processed: the data table holds the job's dates and the used values, and no warning"
INSERT INTO public.import_441_upload (tax_ident, legal_unit_tax_ident, name, remarks, valid_from, valid_to, employees, my_notes)
VALUES ('441000001', '441000000', 'Shop', 'call first', '2020-05-05', '2020-12-31', '7', 'checked');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT state, imported_rows, warning FROM public.import_job WHERE slug = 'import_441';
SELECT state, action, errors, tax_ident_raw, name_raw, valid_from_raw, valid_to_raw, warnings
  FROM public.import_441_data;

\echo "441.6 once the rows have arrived, the file's columns cannot change"
SAVEPOINT after_upload;
\set ON_ERROR_STOP off
SELECT count(*) FROM public.import_job_accept_upload_columns(
           p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_441'),
           p_column_names => ARRAY['tax_ident', 'name']);
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT after_upload;

ROLLBACK;
