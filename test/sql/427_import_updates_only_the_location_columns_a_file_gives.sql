BEGIN;

\i test/setup.sql

-- dbmsxy: locations follow the same contract as the units (test 426). A job's file changes only the
-- location columns it carries (public.import_job_column): Erik's file of tax_ident, latitude and
-- longitude sets the coordinates of each establishment's stored physical location from the job's
-- date, and its address, region and country stay. A blank cell keeps the stored value unless the
-- job clears it (import_job.empty_cells). The strategy is about the unit: update_only needs the
-- establishment to exist, and its location, a piece of the same unit, is inserted or updated
-- (owner 2026-12-01). A unit without a stored location gets one from its coordinates; with no region
-- or country code in the row it takes the domestic country, the location.country_id default, and the
-- missing region is the row's warning (tgy816, owner 2026-12-04, replacing 2026-12-01 12:32).

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- Each establishment's physical and postal locations, by its tax_ident.
CREATE FUNCTION pg_temp.locations(p_tax_ident_prefix text)
RETURNS TABLE (tax_ident text, type public.location_type, valid_from date, valid_until date,
               address_part1 text, postcode text, postplace text, region text, country text,
               latitude numeric, longitude numeric, edit_comment text)
LANGUAGE sql AS $$
    SELECT ei.ident, l.type, l.valid_from, l.valid_until, l.address_part1, l.postcode, l.postplace,
           r.code, c.iso_2, l.latitude, l.longitude, l.edit_comment
      FROM public.location AS l
      JOIN public.external_ident AS ei ON ei.establishment_id = l.establishment_id
      JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
      LEFT JOIN public.region AS r ON r.id = l.region_id
      LEFT JOIN public.country AS c ON c.id = l.country_id
     WHERE ei.ident LIKE p_tax_ident_prefix || '%'
     ORDER BY ei.ident, l.type, l.valid_from;
$$;

-- A job on a job-provided definition, valid from p_from, stating its file's columns.
CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text, p_from date, p_columns text[], p_comment text)
RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
    SELECT id, p_slug, p_from, 'infinity', p_comment, 'never'
      FROM public.import_definition WHERE slug = p_definition;
    SELECT count(*) FROM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug), p_column_names => p_columns);
$$;

-- A legal unit and three establishments of it from 2024-01-01: 427000101 and 427000102 with a
-- physical and a postal address, 427000103 without any location.
SELECT pg_temp.new_job('import_427_lu', 'legal_unit_job_provided', '2024-01-01',
       ARRAY['tax_ident', 'name'], 'Test 427 base');
INSERT INTO public.import_427_lu_upload (tax_ident, name) VALUES ('427000001', 'Legal unit 427');
CALL worker.process_tasks(p_queue => 'import');

SELECT pg_temp.new_job('import_427_es', 'establishment_for_lu_job_provided', '2024-01-01',
       ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'physical_address_part1', 'physical_postcode', 'physical_postplace',
             'physical_region_code', 'latitude', 'longitude', 'postal_address_part1', 'postal_postcode', 'postal_postplace',
             'postal_country_iso_2'],
       'Test 427 base');
INSERT INTO public.import_427_es_upload (tax_ident, legal_unit_tax_ident, name, physical_address_part1, physical_postcode, physical_postplace,
                                         physical_region_code, latitude, longitude, postal_address_part1, postal_postcode, postal_postplace,
                                         postal_country_iso_2) VALUES
    ('427000101', '427000001', 'Erdvig', 'Erdvig', '4770', 'HØVÅG', '42', NULL, NULL, 'Postboks 1', '4770', 'HØVÅG', 'NO'),
    ('427000102', '427000001', 'Bryggen', 'Bryggen 1', '5003', 'BERGEN', '46', '60.397000', '5.324000', 'Postboks 2', '5003', 'BERGEN', 'NO'),
    ('427000103', '427000001', 'No address', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL);
CALL worker.process_tasks(p_queue => 'import');

\echo "427.1 the stored locations before Erik's file"
SELECT * FROM pg_temp.locations('4270001');

-- Erik's file: tax_ident, latitude and longitude only, from 2025-01-01, on establishments that
-- exist; a file without names or legal units only updates (dbmsxy rule 3), so its definition is
-- update_only from here on. 427000102 has a blank latitude and longitude, kept by default.
-- The shipped definition is configured as a migration would (postgres): admin.shipped_row_guard keeps users to enabled.
RESET ROLE;
UPDATE public.import_definition SET strategy = 'update_only' WHERE slug = 'establishment_for_lu_job_provided';
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT pg_temp.new_job('import_427_coords', 'establishment_for_lu_job_provided', '2025-01-01',
       ARRAY['tax_ident', 'latitude', 'longitude'], 'Test 427 coordinates');
INSERT INTO public.import_427_coords_upload (tax_ident, latitude, longitude) VALUES
    ('427000101', '58.123456', '8.234567'),
    ('427000102', '', ''),
    ('427000103', '59.900000', '10.750000');
CALL worker.process_tasks(p_queue => 'import');

\echo "427.2 the coordinates job finishes; every row is used, also for the unit without a location"
SELECT state, error IS NOT NULL AS has_job_error, imported_rows FROM public.import_job WHERE slug = 'import_427_coords';
SELECT row_id, tax_ident_raw, state, action, errors FROM public.import_427_coords_data ORDER BY row_id;

\echo "427.3 coordinates set from 2025-01-01, address, region and country kept; a blank keeps; the unit without a location gets one in the domestic country; postal untouched"
SELECT * FROM pg_temp.locations('4270001');

-- The same blank cells, with the job choosing to clear them.
SELECT pg_temp.new_job('import_427_clear', 'establishment_for_lu_job_provided', '2026-01-01',
       ARRAY['tax_ident', 'latitude', 'longitude'], 'Test 427 clear');
UPDATE public.import_job SET empty_cells = 'upsert' WHERE slug = 'import_427_clear';
INSERT INTO public.import_427_clear_upload (tax_ident, latitude, longitude) VALUES ('427000102', '', '');
CALL worker.process_tasks(p_queue => 'import');

\echo "427.4 with empty_cells upsert, the blank coordinates clear the stored ones from 2026-01-01, the address stays"
SELECT state, error IS NOT NULL AS has_job_error, empty_cells_cleared_count FROM public.import_job WHERE slug = 'import_427_clear';
SELECT * FROM pg_temp.locations('427000102');

-- A postal-only file: the postal postcode changes, the physical location and the rest of the postal address stay.
SELECT pg_temp.new_job('import_427_postal', 'establishment_for_lu_job_provided', '2026-06-01',
       ARRAY['tax_ident', 'postal_postcode'], 'Test 427 postal');
INSERT INTO public.import_427_postal_upload (tax_ident, postal_postcode) VALUES ('427000101', '4771');
CALL worker.process_tasks(p_queue => 'import');

\echo "427.5 a postal postcode alone changes only the postal postcode from 2026-06-01"
SELECT state, error IS NOT NULL AS has_job_error FROM public.import_job WHERE slug = 'import_427_postal';
SELECT * FROM pg_temp.locations('427000101');

-- The unit without a location again, with its region: the region gives the country.
SELECT pg_temp.new_job('import_427_region', 'establishment_for_lu_job_provided', '2025-01-01',
       ARRAY['tax_ident', 'physical_region_code', 'latitude', 'longitude'], 'Test 427 region');
INSERT INTO public.import_427_region_upload (tax_ident, physical_region_code, latitude, longitude) VALUES
    ('427000103', '03', '59.900000', '10.750000');
CALL worker.process_tasks(p_queue => 'import');

\echo "427.6 under update_only the existing unit gets its first physical location, its country from the region"
SELECT state, error IS NOT NULL AS has_job_error, imported_rows FROM public.import_job WHERE slug = 'import_427_region';
SELECT row_id, tax_ident_raw, state, action, errors FROM public.import_427_region_data ORDER BY row_id;
SELECT * FROM pg_temp.locations('427000103');

-- A unit that does not exist, under update_only: refused, nothing stored.
SELECT pg_temp.new_job('import_427_unknown', 'establishment_for_lu_job_provided', '2025-01-01',
       ARRAY['tax_ident', 'physical_region_code', 'latitude', 'longitude'], 'Test 427 unknown');
INSERT INTO public.import_427_unknown_upload (tax_ident, physical_region_code, latitude, longitude) VALUES
    ('427000199', '03', '59.900000', '10.750000');
CALL worker.process_tasks(p_queue => 'import');

\echo "427.7 under update_only a unit that does not exist is skipped, and gets no location"
SELECT row_id, tax_ident_raw, state, action FROM public.import_427_unknown_data ORDER BY row_id;
SELECT count(*) AS locations_of_unknown_unit FROM pg_temp.locations('427000199');

-- Under Empty clears an empty region cell clears the stored region from the job's date.
SELECT pg_temp.new_job('import_427_region_clear', 'establishment_for_lu_job_provided', '2026-09-01',
       ARRAY['tax_ident', 'physical_region_code'], 'Test 427 region clear');
UPDATE public.import_job SET empty_cells = 'upsert' WHERE slug = 'import_427_region_clear';
INSERT INTO public.import_427_region_clear_upload (tax_ident, physical_region_code) VALUES ('427000101', '');
CALL worker.process_tasks(p_queue => 'import');

\echo "427.8 under Empty clears an empty region cell clears the region (and its region version) from 2026-09-01;"
\echo "      the address and country stay"
SELECT state, error IS NOT NULL AS has_job_error, imported_rows FROM public.import_job WHERE slug = 'import_427_region_clear';
SELECT row_id, tax_ident_raw, state, action, errors FROM public.import_427_region_clear_data ORDER BY row_id;
SELECT * FROM pg_temp.locations('427000101');
SELECT l.valid_from, l.region_version_id IS NULL AS no_region_version
  FROM public.location AS l
  JOIN public.external_ident AS ei ON ei.establishment_id = l.establishment_id AND ei.ident = '427000101'
 WHERE l.type = 'physical' ORDER BY l.valid_from;

ROLLBACK;
