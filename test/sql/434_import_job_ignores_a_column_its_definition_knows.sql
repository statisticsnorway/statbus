BEGIN;

\i test/setup.sql

-- dbmsxy: a person may ignore a column of the file that the import definition knows
-- (import_job.ignored_columns): the import then neither writes it nor clears it, as if the file did
-- not have it. An ignored column must be one of the file's columns, and a coordinate is ignored
-- only with the others (a location has both latitude and longitude or neither).

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text, p_from date, p_columns text[])
RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review, upload_columns)
    SELECT id, p_slug, p_from, 'infinity', 'Test 434 (dbmsxy)', false, p_columns
      FROM public.import_definition WHERE slug = p_definition;
$$;

-- The establishment's physical location over time.
CREATE FUNCTION pg_temp.es_location(p_tax_ident text)
RETURNS TABLE (valid_from date, valid_until date, address_part1 text, postcode text, latitude numeric, longitude numeric)
LANGUAGE sql AS $$
    SELECT l.valid_from, l.valid_until, l.address_part1::text, l.postcode::text, l.latitude, l.longitude
      FROM public.location AS l
      JOIN public.external_ident AS ei ON ei.establishment_id = l.establishment_id
     WHERE ei.ident = p_tax_ident AND l.type = 'physical'
     ORDER BY l.valid_from;
$$;

-- A legal unit and an establishment of it from 2024-01-01, with an address, postcode and coordinates.
SELECT pg_temp.new_job('import_434_base_lu', 'legal_unit_job_provided', '2024-01-01', ARRAY['tax_ident', 'name']);
INSERT INTO public.import_434_base_lu_upload (tax_ident, name) VALUES ('434000001', 'Legal unit 434');
SELECT pg_temp.new_job('import_434_base_es', 'establishment_for_lu_job_provided', '2024-01-01',
       ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'physical_address_part1', 'physical_postcode', 'physical_region_code', 'latitude', 'longitude']);
INSERT INTO public.import_434_base_es_upload (tax_ident, legal_unit_tax_ident, name, physical_address_part1, physical_postcode, physical_region_code, latitude, longitude)
VALUES ('434000101', '434000001', 'Establishment 434', 'Bryggen 1', '5003', '46', '60.397000', '5.324000');
CALL worker.process_tasks(p_queue => 'import');
SELECT * FROM pg_temp.es_location('434000101');

\echo "434.1 an ignored column must be one of the file's columns; a lone coordinate cannot be ignored"
SELECT pg_temp.new_job('import_434_refused', 'establishment_for_lu_job_provided', '2025-01-01', ARRAY['tax_ident', 'latitude', 'longitude', 'physical_postcode']);
SAVEPOINT refused;
\set ON_ERROR_STOP off
\set VERBOSITY terse
UPDATE public.import_job SET ignored_columns = ARRAY['physical_address_part1'] WHERE slug = 'import_434_refused';
ROLLBACK TO SAVEPOINT refused;
UPDATE public.import_job SET ignored_columns = ARRAY['latitude'] WHERE slug = 'import_434_refused';
ROLLBACK TO SAVEPOINT refused;
\set ON_ERROR_STOP on
\set VERBOSITY default

\echo "434.2 the file's postcode and coordinates, with the postcode ignored and its empty cells set to clear: from 2025-01-01 the coordinates change, the postcode and address keep"
SELECT pg_temp.new_job('import_434_ignore', 'establishment_for_lu_job_provided', '2025-01-01', ARRAY['tax_ident', 'latitude', 'longitude', 'physical_postcode']);
UPDATE public.import_job SET ignored_columns = ARRAY['physical_postcode'], empty_cells = 'clear' WHERE slug = 'import_434_ignore';
INSERT INTO public.import_434_ignore_upload (tax_ident, latitude, longitude, physical_postcode) VALUES ('434000101', '61.000000', '6.000000', '');
CALL worker.process_tasks(p_queue => 'import');
SELECT state, error IS NOT NULL AS has_job_error, empty_cells_cleared_count FROM public.import_job WHERE slug = 'import_434_ignore';
SELECT * FROM pg_temp.es_location('434000101');

\echo "434.3 a clone ignores what its source ignored"
SELECT (public.import_job_clone((SELECT id FROM public.import_job WHERE slug = 'import_434_ignore'), 'import_434_clone')).slug;
SELECT slug, upload_columns, ignored_columns, empty_cells FROM public.import_job WHERE slug = 'import_434_clone';

ROLLBACK;
