BEGIN;

\i test/setup.sql

-- dbmsxy: a clone of an import job (public.import_job_clone) states the columns its source's file
-- carried (import_job.upload_columns) before it copies the source's rows, and keeps the source's
-- choice for empty cells, so the clone writes what the source wrote. A source from before jobs
-- stated their columns carried its whole upload table, and the clone states all of it.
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
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review, upload_columns)
SELECT id, 'import_433_base', '2025-01-01', 'infinity', 'Test 433 base', false,
       ARRAY['tax_ident', 'name', 'sector_code', 'unit_size_code']
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
INSERT INTO public.import_433_base_upload (tax_ident, name, sector_code, unit_size_code) VALUES
    ('433000001', 'Clone One', '1110', 'sml'),
    ('433000002', 'Clone Two', '1110', 'sml');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows FROM public.import_job WHERE slug = 'import_433_base';
SELECT * FROM pg_temp.lu_values('433');

\echo "433.2 a job whose file has tax_ident, name and unit_size_code, with a blank size cell cleared per column"
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review,
                               upload_columns, empty_cells, empty_cells_clear_columns)
SELECT id, 'import_433_source', '2025-06-01', 'infinity', 'Test 433 source', false,
       ARRAY['tax_ident', 'name', 'unit_size_code'], 'per_column', ARRAY['unit_size_code']
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
INSERT INTO public.import_433_source_upload (tax_ident, name, unit_size_code) VALUES
    ('433000001', 'Clone One renamed', 'lrg'),
    ('433000002', 'Clone Two renamed', '');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, empty_cells_cleared_count FROM public.import_job WHERE slug = 'import_433_source';

\echo "433.3 its clone states the same columns and empty-cell choice, and has the source's rows"
SELECT (public.import_job_clone((SELECT id FROM public.import_job WHERE slug = 'import_433_source'), 'import_433_clone')).slug;
SELECT slug, state, upload_columns, empty_cells, empty_cells_clear_columns, total_rows
  FROM public.import_job WHERE slug = 'import_433_clone';

\echo "433.4 processed, the clone writes what the source wrote (its edit comment shows it): names and sizes, the sector kept, size 2 cleared"
UPDATE public.import_job SET edit_comment = 'Test 433 clone' WHERE slug = 'import_433_clone';
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, empty_cells_cleared_count FROM public.import_job WHERE slug = 'import_433_clone';
SELECT * FROM pg_temp.lu_values('433');

\echo "433.5 a source from before jobs stated their columns: its clone states every column of the source's upload table"
UPDATE public.import_job SET upload_columns = NULL WHERE slug = 'import_433_base';
SELECT (public.import_job_clone((SELECT id FROM public.import_job WHERE slug = 'import_433_base'), 'import_433_old_clone')).slug;
SELECT slug, state, empty_cells, total_rows FROM public.import_job WHERE slug = 'import_433_old_clone';
SELECT upload_columns @> ARRAY['tax_ident', 'name', 'sector_code', 'unit_size_code'] AS states_the_file_columns,
       upload_columns = (SELECT array_agg(c.column_name::text ORDER BY c.ordinal_position)
                           FROM information_schema.columns AS c
                          WHERE c.table_schema = 'public' AND c.table_name = 'import_433_base_upload') AS states_the_whole_upload_table
  FROM public.import_job WHERE slug = 'import_433_old_clone';

ROLLBACK;
