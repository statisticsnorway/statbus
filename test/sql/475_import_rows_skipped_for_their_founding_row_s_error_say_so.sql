-- gwn5mm: a row of a unit whose other rows have an error is skipped in analysis. It carries the error
-- under its data column founding_row_id with the text 'Error propagated from row N' (or 'rows N, M'),
-- as a row whose founding row has a warning carries 'Warning propagated from founding row N'.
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
SELECT id, 'import_475', 'Test 475 (gwn5mm)', 'always'
  FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
SELECT public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_475'),
    p_column_names => ARRAY['tax_ident', 'name', 'valid_from', 'valid_to', 'physical_address_part1',
                            'physical_postcode', 'physical_country_iso_2', 'physical_region_code']) IS NULL AS accepted;
-- Unit A: its founding row has no name. Unit B: its first two rows have no name. Unit C: OK.
INSERT INTO public.import_475_upload (tax_ident, name, valid_from, valid_to, physical_address_part1,
                                      physical_postcode, physical_country_iso_2, physical_region_code) VALUES
  ('947200001', '', '2023-01-01', '2023-12-31', 'Storgata 1', '0155', 'NO', '0301'),
  ('947200001', 'A 2024', '2024-01-01', '2024-12-31', 'Storgata 1', '0155', 'NO', '0301'),
  ('947200001', 'A 2025', '2025-01-01', 'infinity', 'Storgata 1', '0155', 'NO', '0301'),
  ('947200002', '', '2023-01-01', '2023-12-31', 'Storgata 2', '0155', 'NO', '0301'),
  ('947200002', '', '2024-01-01', '2024-12-31', 'Storgata 2', '0155', 'NO', '0301'),
  ('947200002', 'B 2025', '2025-01-01', 'infinity', 'Storgata 2', '0155', 'NO', '0301'),
  ('947200010', 'C', '2023-01-01', 'infinity', 'Storgata 3', '0155', 'NO', '0301');
COMMIT;

\echo "475.1 analysis finds every error: the job is in review, the skipped rows name their source rows under founding_row_id"
CALL worker.process_tasks(p_queue => 'import');
SELECT state, error_count FROM public.import_job WHERE slug = 'import_475';
SELECT row_id, founding_row_id, name_raw, state, action, errors
  FROM public.import_475_data ORDER BY row_id;
