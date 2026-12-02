BEGIN;

\i test/setup.sql

-- cpmwx2 (owner 2026-12-01 22:26): a job is cloned in one of two ways, named by what they copy.
-- public.import_job_clone_settings makes a new job with every setting of its source and no rows: it
-- waits for a file. public.import_job_clone_settings_and_upload makes the same job, then states the
-- source's file columns and copies its uploaded rows, so it runs the same data again. Both make the
-- same settings, defined once in import_job_clone_settings.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

SET LOCAL test.upload_columns_default = 'off';

-- A job's settings, the values a clone carries.
CREATE FUNCTION pg_temp.settings(p_slug text)
RETURNS TABLE (slug text, definition text, description text, note text, time_frame_ident text,
               default_valid_from date, default_valid_to date, data_source text, analysis_batch_size integer,
               processing_batch_size integer, review public.import_review_mode, edit_comment text,
               empty_cells public.import_empty_cells, state public.import_job_state, upload_rows bigint)
LANGUAGE plpgsql AS $$
DECLARE
    v_rows bigint;
    v_table text;
BEGIN
    SELECT j.upload_table_name INTO v_table FROM public.import_job AS j WHERE j.slug = p_slug;
    EXECUTE format('SELECT count(*) FROM public.%I', v_table) INTO v_rows;
    RETURN QUERY
    SELECT j.slug, d.slug::text, j.description, j.note, j.time_frame_ident, j.default_valid_from, j.default_valid_to,
           j.default_data_source_code, j.analysis_batch_size, j.processing_batch_size, j.review, j.edit_comment,
           j.empty_cells, j.state, v_rows
      FROM public.import_job AS j JOIN public.import_definition AS d ON d.id = j.definition_id
     WHERE j.slug = p_slug;
END $$;

\echo "449.1 a source job with every setting given, its file stated and two rows uploaded"
INSERT INTO public.import_job (definition_id, slug, description, note, default_valid_from, default_valid_to,
                               default_data_source_code, analysis_batch_size, processing_batch_size, review,
                               edit_comment, empty_cells)
SELECT id, 'import_449_source', 'Legal units 449', 'A note for 449', '2025-01-01', 'infinity',
       'census', 1000, 500, 'always', 'Test 449 source', 'upsert'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_449_source'),
    p_column_names => ARRAY['tax_ident', 'name']);
INSERT INTO public.import_449_source_upload (tax_ident, name) VALUES ('449000001', 'One'), ('449000002', 'Two');
SELECT * FROM pg_temp.settings('import_449_source');

\echo "449.2 clone settings: every setting of the source, no rows, waiting for a file"
SELECT (public.import_job_clone_settings((SELECT id FROM public.import_job WHERE slug = 'import_449_source'), 'import_449_settings')).slug;
SELECT * FROM pg_temp.settings('import_449_settings');
SELECT count(*) AS file_columns FROM public.import_job_column AS jc JOIN public.import_job AS j ON j.id = jc.job_id
 WHERE j.slug = 'import_449_settings';

\echo "449.3 clone settings with a review mode chosen for the new job"
SELECT (public.import_job_clone_settings((SELECT id FROM public.import_job WHERE slug = 'import_449_source'), 'import_449_settings_never', 'never')).review;

\echo "449.4 clone settings and upload: the same settings, the source's file columns and every uploaded row"
SELECT (public.import_job_clone_settings_and_upload((SELECT id FROM public.import_job WHERE slug = 'import_449_source'), 'import_449_upload')).slug;
SELECT * FROM pg_temp.settings('import_449_upload');
SELECT jc.ordinal, jc.column_name, jc.use FROM public.import_job_column AS jc JOIN public.import_job AS j ON j.id = jc.job_id
 WHERE j.slug = 'import_449_upload' ORDER BY jc.ordinal;
SELECT row_id, tax_ident, name FROM public.import_449_upload_upload ORDER BY row_id;

\echo "449.6 a clone carries its source's data source only while it is in use: once census is disabled,"
\echo "      the clone has none (the job's data source fills every row whose file gives none, bsxvn7)"
UPDATE public.data_source SET enabled = false WHERE code = 'census';
SELECT (public.import_job_clone_settings((SELECT id FROM public.import_job WHERE slug = 'import_449_source'), 'import_449_disabled_source')).default_data_source_code;

\echo "449.5 the job's former clone function is gone: one name for each way of cloning"
SELECT count(*) AS import_job_clone_functions FROM pg_proc AS p JOIN pg_namespace AS n ON n.oid = p.pronamespace
 WHERE n.nspname = 'public' AND p.proname = 'import_job_clone';

ROLLBACK;
