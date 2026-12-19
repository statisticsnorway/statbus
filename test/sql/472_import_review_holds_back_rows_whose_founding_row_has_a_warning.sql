-- gwn5mm: a unit's first row in the file (its founding row) has a warning, its later rows are OK.
-- Each later row carries a warning naming its founding row, so "Approve OK rows" holds it back with
-- the founding row; the other units import and the job finishes.
\i test/setup.sql
\set ON_ERROR_STOP on

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all
INSERT INTO public.import_job (definition_id, slug, edit_comment, review)
SELECT id, 'import_472', 'Test 472 (gwn5mm)', 'always'
  FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
SELECT public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_472'),
    p_column_names => ARRAY['tax_ident', 'name', 'valid_from', 'valid_to', 'physical_address_part1',
                            'physical_postcode', 'physical_country_iso_2', 'physical_region_code']) IS NULL AS accepted;
INSERT INTO public.import_472_upload (tax_ident, name, valid_from, valid_to, physical_address_part1,
                                      physical_postcode, physical_country_iso_2, physical_region_code) VALUES
  ('947200001', 'A founding row, no region', '2023-01-01', '2023-12-31', 'Storgata 1', '0155', 'NO', ''),
  ('947200001', 'A 2024', '2024-01-01', '2024-12-31', 'Storgata 1', '0155', 'NO', '0301'),
  ('947200001', 'A 2025', '2025-01-01', 'infinity', 'Storgata 1', '0155', 'NO', '0301'),
  ('947200002', 'B', '2023-01-01', 'infinity', 'Storgata 2', '0155', 'NO', '0301');
COMMIT;

\echo "472.1 in review, the later rows of unit A carry a warning naming their founding row"
CALL worker.process_tasks(p_queue => 'import');
SELECT state, warning_count FROM public.import_job WHERE slug = 'import_472';
SELECT row_id, founding_row_id, name_raw, state, action, warnings
  FROM public.import_472_data ORDER BY row_id;
\echo "472.2 Approve OK rows counts unit B's row only"
SELECT count(*) AS approve_ok_rows
  FROM public.import_472_data
 WHERE state = 'analysed' AND action = 'use' AND (warnings IS NULL OR warnings = '{}'::jsonb);

\echo "472.3 approved for its OK rows, the job finishes: unit A is held back, unit B is imported"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
UPDATE public.import_job SET state = 'approved', approved_rows = 'ok' WHERE slug = 'import_472';
COMMIT;
CALL worker.process_tasks(p_queue => 'import');
SELECT state, error, imported_rows, held_back_warning_row_count FROM public.import_job WHERE slug = 'import_472';
SELECT row_id, state, action, errors FROM public.import_472_data ORDER BY row_id;
SELECT lu.name FROM public.legal_unit AS lu
  JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id
 WHERE ei.ident IN ('947200001', '947200002') ORDER BY lu.name;
