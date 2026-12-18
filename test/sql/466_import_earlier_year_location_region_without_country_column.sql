BEGIN;

\i test/setup.sql

-- tgy816 (jo job 33, Morocco report): a legal-unit file without a physical_country_iso_2 column,
-- whose rows all give a domestic physical region, is imported for 2024 and then for 2023.
-- The 2023 job adds a year before the unit's stored physical location. The region gives the
-- country, so the 2023 job imports the row with the region's country.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

CREATE FUNCTION pg_temp.new_job(p_slug text, p_from date, p_to date, p_columns text[])
RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, default_data_source_code, review)
    SELECT id, p_slug, p_from, p_to, 'nlr', 'never'
      FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
    SELECT count(*) FROM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
        p_column_names => p_columns);
$$;

-- Both files: address, postplace and region, no country column (as Morocco's first upload).
SELECT pg_temp.new_job('import_466_2024', '2024-01-01', '2024-12-31',
       ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_postplace', 'physical_region_code']);
INSERT INTO public.import_466_2024_upload (tax_ident, name, physical_address_part1, physical_postplace, physical_region_code)
VALUES ('465000001', 'Domestic unit', 'Storgata 1', 'OSLO', '0301');
CALL worker.process_tasks(p_queue => 'import');

\echo "466.1 the 2024 job stores the unit with its physical location in the region's country"
SELECT row_id, state, action, errors - 'context' AS errors FROM public.import_466_2024_data;
SELECT state, error IS NOT NULL AS has_job_error, imported_rows FROM public.import_job WHERE slug = 'import_466_2024';
SELECT l.type, l.valid_range, r.code AS region, c.iso_2 FROM public.location AS l
  JOIN public.external_ident AS ei ON ei.legal_unit_id = l.legal_unit_id AND ei.ident = '465000001'
  LEFT JOIN public.region AS r ON r.id = l.region_id
  LEFT JOIN public.country AS c ON c.id = l.country_id ORDER BY l.type, l.valid_range;

SELECT pg_temp.new_job('import_466_2023', '2023-01-01', '2023-12-31',
       ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_postplace', 'physical_region_code']);
INSERT INTO public.import_466_2023_upload (tax_ident, name, physical_address_part1, physical_postplace, physical_region_code)
VALUES ('465000001', 'Domestic unit', 'Storgata 1', 'OSLO', '0301');
CALL worker.process_tasks(p_queue => 'import');

\echo "466.2 the 2023 job imports the row; the physical location, equal in 2023 and 2024, is one period [2023-01-01,2025-01-01) with its address and the region's country"
SELECT state, error IS NOT NULL AS has_job_error, error::jsonb->>'error_in_processing_batch' AS processing_error, imported_rows
  FROM public.import_job WHERE slug = 'import_466_2023';
SELECT row_id, operation, state, action, errors - 'context' AS errors
  FROM public.import_466_2023_data ORDER BY row_id;
-- Adjacent periods with equal data merge by design (sql_saga temporal_merge), so the 2023 row
-- extends the 2024 location instead of adding a second one.
SELECT l.type, l.valid_range, l.address_part1, l.postplace, r.code AS region, c.iso_2 FROM public.location AS l
  JOIN public.external_ident AS ei ON ei.legal_unit_id = l.legal_unit_id AND ei.ident = '465000001'
  LEFT JOIN public.region AS r ON r.id = l.region_id
  LEFT JOIN public.country AS c ON c.id = l.country_id ORDER BY l.type, l.valid_range;

ROLLBACK;
