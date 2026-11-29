BEGIN;

\i test/setup.sql

-- dbmsxy: with empty_cells = per_column the person ticks the columns whose empty cells clear the
-- stored value. Only columns an import can clear may be ticked: public.clearable_columns(job) names
-- them per job (a PostgREST computed column, ?select=*,clearable_columns), and the job refuses a
-- ticked column outside it, naming it. A unit always keeps its name, status, identifiers and links;
-- a location always keeps its country. Coordinates are cleared together (a location has both
-- latitude and longitude or neither, and altitude only with them): latitude, longitude and altitude
-- are ticked as one. A ticked column clears only its own stored value.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text, p_from date, p_columns text[])
RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review, upload_columns)
    SELECT id, p_slug, p_from, 'infinity', 'Test 428 (dbmsxy)', false, p_columns
      FROM public.import_definition WHERE slug = p_definition;
$$;

\echo "428.1 the columns each definition's empty cells may clear"
SELECT pg_temp.new_job('import_428_lu', 'legal_unit_job_provided', '2024-01-01', ARRAY['tax_ident', 'name']);
SELECT pg_temp.new_job('import_428_es', 'establishment_for_lu_job_provided', '2024-01-01', ARRAY['tax_ident', 'legal_unit_tax_ident', 'name']);
SELECT pg_temp.new_job('import_428_inf', 'establishment_without_lu_job_provided', '2024-01-01', ARRAY['tax_ident', 'name']);
SELECT j.slug, public.clearable_columns(j) AS clearable_columns
  FROM public.import_job AS j WHERE j.slug IN ('import_428_lu', 'import_428_es', 'import_428_inf') ORDER BY j.slug;

\echo "428.2 a ticked column that cannot be cleared is refused, naming it; so is one coordinate without the others"
UPDATE public.import_job SET upload_columns = ARRAY['tax_ident', 'name', 'status_code', 'latitude', 'longitude'] WHERE slug = 'import_428_es';
SAVEPOINT refused;
\set ON_ERROR_STOP off
\set VERBOSITY terse
UPDATE public.import_job SET empty_cells = 'per_column', empty_cells_clear_columns = ARRAY['name', 'status_code', 'latitude']
 WHERE slug = 'import_428_es';
ROLLBACK TO SAVEPOINT refused;
UPDATE public.import_job SET empty_cells = 'per_column', empty_cells_clear_columns = ARRAY['latitude']
 WHERE slug = 'import_428_es';
\set ON_ERROR_STOP on
\set VERBOSITY terse
ROLLBACK TO SAVEPOINT refused;

\echo "428.2b a job created with its per-column choice keeps it (the check reads the definition the job is created with)"
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review,
                               upload_columns, empty_cells, empty_cells_clear_columns)
SELECT id, 'import_428_insert_percol', '2024-01-01', 'infinity', 'Test 428 (dbmsxy)', false,
       ARRAY['tax_ident', 'unit_size_code', 'latitude', 'longitude'], 'per_column', ARRAY['unit_size_code', 'latitude', 'longitude']
  FROM public.import_definition WHERE slug = 'establishment_for_lu_job_provided';
SELECT slug, empty_cells, empty_cells_clear_columns FROM public.import_job WHERE slug = 'import_428_insert_percol';

-- A legal unit and an establishment of it from 2024-01-01 with a physical location and coordinates.
SELECT pg_temp.new_job('import_428_base_lu', 'legal_unit_job_provided', '2024-01-01', ARRAY['tax_ident', 'name']);
INSERT INTO public.import_428_base_lu_upload (tax_ident, name) VALUES ('428000001', 'Legal unit 428');
SELECT pg_temp.new_job('import_428_base_es', 'establishment_for_lu_job_provided', '2024-01-01',
       ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'physical_address_part1', 'physical_postcode', 'physical_region_code', 'latitude', 'longitude']);
INSERT INTO public.import_428_base_es_upload (tax_ident, legal_unit_tax_ident, name, physical_address_part1, physical_postcode, physical_region_code, latitude, longitude)
VALUES ('428000101', '428000001', 'Establishment 428', 'Bryggen 1', '5003', '46', '60.397000', '5.324000');
CALL worker.process_tasks(p_queue => 'import');

\echo "428.3 per column: the ticked coordinates clear from 2025-01-01, the blank postcode and the address keep"
SELECT pg_temp.new_job('import_428_percol', 'establishment_for_lu_job_provided', '2025-01-01', ARRAY['tax_ident', 'latitude', 'longitude', 'physical_postcode']);
UPDATE public.import_job SET empty_cells = 'per_column', empty_cells_clear_columns = ARRAY['latitude', 'longitude'] WHERE slug = 'import_428_percol';
INSERT INTO public.import_428_percol_upload (tax_ident, latitude, longitude, physical_postcode) VALUES ('428000101', '', '', '');
CALL worker.process_tasks(p_queue => 'import');
SELECT state, error IS NOT NULL AS has_job_error, empty_cells_cleared_count FROM public.import_job WHERE slug = 'import_428_percol';
SELECT l.valid_from, l.valid_until, l.address_part1, l.postcode, l.latitude, l.longitude, l.edit_comment
  FROM public.location AS l
  JOIN public.external_ident AS ei ON ei.establishment_id = l.establishment_id
 WHERE ei.ident = '428000101' AND l.type = 'physical'
 ORDER BY l.valid_from;

ROLLBACK;
