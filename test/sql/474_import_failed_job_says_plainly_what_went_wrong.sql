BEGIN;

\i test/setup.sql

-- tvmtk4: a failed import job says plainly what went wrong. A date in the job's form that is not a
-- real day (2010-02-31) is named as such, and its job message gives no advice to change the format.
-- Every date failure says in one sentence why the whole job is refused. Downloads read each error
-- as plain text under the file's own column name (import.issues_text).

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

CREATE FUNCTION pg_temp.new_job(p_slug text, p_date_format public.import_date_format)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review, date_format)
    SELECT id, p_slug, '2024-01-01', 'infinity', 'Test 474 ' || p_slug, 'never', p_date_format
      FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
    PERFORM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
        p_column_names => ARRAY['tax_ident', 'name', 'birth_date', 'death_date', 'sector_code']);
END $$;

\echo "474.1 2010-02-31 in a YYYY-MM-DD job is not a real day; the message says why nothing was imported and asks to correct the date, not to change the format"
SELECT pg_temp.new_job('import_474_nonday', 'YYYY-MM-DD');
INSERT INTO public.import_474_nonday_upload (tax_ident, name, birth_date, death_date, sector_code) VALUES
    ('474000001', 'No such day', '2010-02-31', NULL, '1110'),
    ('474000002', 'A real day', '2010-03-01', NULL, '1110');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error::jsonb->>'error' AS message, error_count FROM public.import_job WHERE slug = 'import_474_nonday';
SELECT row_id, birth_date_raw, state, errors FROM public.import_474_nonday_data ORDER BY row_id;

\echo "474.2 a file with both a date in another form and a day that does not exist: each is named, and the advice is to choose the format in Advanced"
SELECT pg_temp.new_job('import_474_both', 'YYYY-MM-DD');
INSERT INTO public.import_474_both_upload (tax_ident, name, birth_date, death_date, sector_code) VALUES
    ('474000101', 'Day first', '17/08/2010', NULL, '1110'),
    ('474000102', 'No such day', '2010-02-30', '2011-04-31', '1110');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error::jsonb->>'error' AS message, error_count FROM public.import_job WHERE slug = 'import_474_both';
SELECT row_id, state, errors FROM public.import_474_both_data ORDER BY row_id;

\echo "474.3 a download reads each row's issues as plain text under the file's column name; no issues read empty"
SELECT d.row_id, import.issues_text(d.errors, j) AS errors_text, import.issues_text(d.warnings, j) AS warnings_text
  FROM public.import_474_both_data AS d, public.import_job AS j
 WHERE j.slug = 'import_474_both'
 ORDER BY d.row_id;
SELECT import.issues_text('{"physical_region_code_raw": null}'::jsonb, j) AS missing_value
  FROM public.import_job AS j WHERE j.slug = 'import_474_both';

\echo "474.4 a column is named as the job's mapping names it in the file, such as fødselsdato for birth_date"
SELECT import.issues_text('{"birth_date_raw": "17/08/2010 is not a date in the form YYYY-MM-DD", "name_raw": "Missing mandatory value"}'::jsonb,
       jsonb_populate_record(NULL::public.import_job, jsonb_build_object('definition_snapshot', jsonb_build_object('import_mapping_list', jsonb_build_array(
           jsonb_build_object('source_column', jsonb_build_object('column_name', 'fødselsdato'),
                              'target_data_column', jsonb_build_object('column_name', 'birth_date_raw')),
           jsonb_build_object('source_column', jsonb_build_object('column_name', 'navn'),
                              'target_data_column', jsonb_build_object('column_name', 'name_raw'))))))) AS errors_text;

\echo "474.5 dates in another form: the message names the column and an example, says why nothing was imported, and gives both remedies"
SELECT pg_temp.new_job('import_474_form', 'YYYY-MM-DD');
INSERT INTO public.import_474_form_upload (tax_ident, name, birth_date, death_date, sector_code) VALUES
    ('474000201', 'Day first', '01.02.1999', NULL, '1110'),
    ('474000202', 'Day first too', '17.08.2010', NULL, '1110');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error::jsonb->>'error' AS message, error_count FROM public.import_job WHERE slug = 'import_474_form';

ROLLBACK;
