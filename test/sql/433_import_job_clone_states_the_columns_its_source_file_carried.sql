BEGIN;

\i test/setup.sql

-- dbmsxy: a clone of an import job's settings and upload (public.import_job_clone_settings_and_upload) states the columns its source's file
-- carried (public.import_job_column) before it copies the source's rows, and keeps the source's
-- choice for empty cells, so the clone writes what the source wrote. The clone reads those columns
-- against the definition as it is now: a column it no longer knows is listed as unknown.
-- Every job here is created without test/setup.sql's column default, as in production.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

SET LOCAL test.upload_columns_default = 'off';

-- The legal units a job wrote, with the values a clone can change, by tax_ident.
CREATE FUNCTION pg_temp.lu_values(p_tax_ident_prefix text)
RETURNS TABLE (tax_ident text, valid_from date, name text, sector text, unit_size text, edit_comment text)
LANGUAGE sql AS $$
    SELECT ei.ident, lu.valid_from, lu.name, s.code, us.code, lu.edit_comment
      FROM public.legal_unit AS lu
      JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id
      JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
      LEFT JOIN public.sector AS s ON s.id = lu.sector_id
      LEFT JOIN public.unit_size AS us ON us.id = lu.unit_size_id
     WHERE ei.ident LIKE p_tax_ident_prefix || '%'
     ORDER BY ei.ident, lu.valid_from;
$$;

\echo "433.1 a base load: two legal units with a sector and a size"
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_433_base', '2025-01-01', 'infinity', 'Test 433 base', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_433_base'),
    p_column_names => ARRAY['tax_ident', 'name', 'sector_code', 'unit_size_code']);
INSERT INTO public.import_433_base_upload (tax_ident, name, sector_code, unit_size_code) VALUES
    ('433000001', 'Clone One', '1110', 'sml'),
    ('433000002', 'Clone Two', '1110', 'sml');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows FROM public.import_job WHERE slug = 'import_433_base';
SELECT * FROM pg_temp.lu_values('433');

\echo "433.2 a job whose file has tax_ident, name and unit_size_code, whose empty cells clear (upsert)"
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review, empty_cells)
SELECT id, 'import_433_source', '2025-06-01', 'infinity', 'Test 433 source', 'never', 'upsert'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_433_source'),
    p_column_names => ARRAY['tax_ident', 'name', 'unit_size_code']);
INSERT INTO public.import_433_source_upload (tax_ident, name, unit_size_code) VALUES
    ('433000001', 'Clone One renamed', 'lrg'),
    ('433000002', 'Clone Two renamed', '');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, empty_cells_cleared_count FROM public.import_job WHERE slug = 'import_433_source';

\echo "433.3 its clone states the same columns and empty-cell choice, and has the source's rows"
SELECT (public.import_job_clone_settings_and_upload((SELECT id FROM public.import_job WHERE slug = 'import_433_source'), 'import_433_clone')).slug;
SELECT slug, state, empty_cells, total_rows
  FROM public.import_job WHERE slug = 'import_433_clone';
SELECT jc.ordinal, jc.column_name, jc.use
  FROM public.import_job_column AS jc JOIN public.import_job AS j ON j.id = jc.job_id
 WHERE j.slug = 'import_433_clone' ORDER BY jc.ordinal;

\echo "433.4 processed, the clone writes what the source wrote (its edit comment shows it): names and sizes, the sector kept, size 2 cleared"
UPDATE public.import_job SET edit_comment = 'Test 433 clone' WHERE slug = 'import_433_clone';
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, empty_cells_cleared_count FROM public.import_job WHERE slug = 'import_433_clone';
SELECT * FROM pg_temp.lu_values('433');

\echo "433.5 a clone made after the definition dropped a column lists it as unknown, and does not read it"
-- The shipped definition is configured as a migration would (postgres): admin.shipped_row_guard keeps users to enabled.
RESET ROLE;
DELETE FROM public.import_source_column AS sc
 USING public.import_definition AS d
 WHERE d.id = sc.definition_id AND d.slug = 'legal_unit_job_provided' AND sc.column_name = 'sector_code';
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT (public.import_job_clone_settings_and_upload((SELECT id FROM public.import_job WHERE slug = 'import_433_base'), 'import_433_late_clone')).slug;
SELECT jc.ordinal, jc.column_name, jc.use
  FROM public.import_job_column AS jc JOIN public.import_job AS j ON j.id = jc.job_id
 WHERE j.slug = 'import_433_late_clone' ORDER BY jc.ordinal;
SELECT slug, state, total_rows FROM public.import_job WHERE slug = 'import_433_late_clone';

ROLLBACK;
