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

\echo "474.6 a date failure lets analysis finish: the bad birth_date is its row's error (not a warning), a missing name in another row is still found, and the job fails after analysis without reaching review, though its review is always. Analysis ends like any job's: the row without problems is analysed, not left analysing"
-- Each state the job takes is noted, so the test sees the states it passed through.
RESET ROLE;
CREATE TABLE pg_temp.test_474_state_seen (slug text, state public.import_job_state, seq serial);
CREATE FUNCTION pg_temp.note_state() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.slug = 'import_474_full' AND NEW.state IS DISTINCT FROM OLD.state THEN
        INSERT INTO pg_temp.test_474_state_seen (slug, state) VALUES (NEW.slug, NEW.state);
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER test_474_note_state AFTER UPDATE OF state ON public.import_job FOR EACH ROW EXECUTE FUNCTION pg_temp.note_state();
GRANT ALL ON pg_temp.test_474_state_seen, pg_temp.test_474_state_seen_seq_seq TO PUBLIC;
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT pg_temp.new_job('import_474_full', 'YYYY-MM-DD');
UPDATE public.import_job SET review = 'always' WHERE slug = 'import_474_full';
INSERT INTO public.import_474_full_upload (tax_ident, name, birth_date, death_date, sector_code) VALUES
    ('474000301', 'Day first', '01.02.1999', NULL, '1110'),
    ('474000302', '', '2001-02-03', NULL, '1110'),
    ('474000303', 'Fine', '2002-03-04', NULL, '1110');
CALL worker.process_tasks(p_queue => 'import');
SELECT state, error::jsonb->>'error' AS message, error_count, warning_count,
       completed_analysis_steps_weighted = total_analysis_steps_weighted AS analysis_complete,
       analysis_stop_at IS NOT NULL AS analysis_stopped, processing_start_at IS NULL AS never_processed
  FROM public.import_job WHERE slug = 'import_474_full';
SELECT string_agg(state::text, ' -> ' ORDER BY seq) AS states_seen FROM pg_temp.test_474_state_seen;
SELECT row_id, state, action, birth_date_raw, birth_date, errors, warnings FROM public.import_474_full_data ORDER BY row_id;
SELECT COUNT(*) AS legal_units_imported FROM public.legal_unit WHERE name IN ('Day first', 'Fine');

\echo "474.7 birth_date and death_date belong to the date_consistency step: a custom definition that maps birth_date without that step is invalid, so no date is lost"
INSERT INTO public.import_definition (slug, name, note, strategy, mode, valid_time_from, valid)
VALUES ('legal_unit_474_no_dates_step', 'Test 474 no date step', 'Maps birth_date without date_consistency', 'insert_or_update', 'legal_unit', 'job_provided', false);
INSERT INTO public.import_definition_step (definition_id, step_id)
SELECT (SELECT id FROM public.import_definition WHERE slug = 'legal_unit_474_no_dates_step'), ds.step_id
  FROM public.import_definition_step AS ds JOIN public.import_step AS s ON s.id = ds.step_id
 WHERE ds.definition_id = (SELECT id FROM public.import_definition WHERE slug = 'legal_unit_job_provided')
   AND s.code <> 'date_consistency';
INSERT INTO public.import_source_column (definition_id, column_name, priority)
VALUES ((SELECT id FROM public.import_definition WHERE slug = 'legal_unit_474_no_dates_step'), 'birth_date', 1);
INSERT INTO public.import_mapping (definition_id, source_column_id, target_data_column_id)
SELECT sc.definition_id, sc.id, dc.id
  FROM public.import_source_column AS sc
  JOIN public.import_data_column AS dc ON dc.column_name = 'birth_date_raw'
 WHERE sc.definition_id = (SELECT id FROM public.import_definition WHERE slug = 'legal_unit_474_no_dates_step');
SELECT slug, valid,
       validation_error LIKE '%targets data column "birth_date_raw" in step "date_consistency", but this step is not part of the definition%' AS refuses_birth_date_without_its_step
  FROM public.import_definition WHERE slug = 'legal_unit_474_no_dates_step';

ROLLBACK;
