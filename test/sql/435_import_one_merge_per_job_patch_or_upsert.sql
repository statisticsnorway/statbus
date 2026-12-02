BEGIN;

\i test/setup.sql

-- dbmsxy check 11: one merge per job. A job answers what an empty cell does in one word, for the
-- whole job (import_job.empty_cells): patch, the default ("Empty keeps"), keeps the stored value;
-- upsert ("Empty clears") clears it. The merge source carries only the file's columns, plus what
-- analysis supplies, so a column the file does not have is untouched in both. Status has a column
-- default (public.status_assigned_by_default): a file without a status column keeps every unit's
-- stored statuses, and a stretch the merge adds takes the default; under upsert an empty status
-- returns to the default, as an insert without the column would. A required value (a name) cannot
-- be emptied: under upsert a blank one is refused by analysis, so processing never fails.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- A job of a definition: which units it may touch is the job's own choice (public.import_job.strategy,
-- owner 2026-12-02 13:44): the one row of test_435_strategy, set per part below; NULL takes the definition's.
CREATE TEMP TABLE test_435_strategy (strategy public.import_strategy);
CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text, p_from date, p_columns text[], p_empty_cells text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review, strategy)
    SELECT id, p_slug, p_from, 'infinity', 'Test 435 ' || p_slug, 'never', (SELECT t.strategy FROM pg_temp.test_435_strategy AS t)
      FROM public.import_definition WHERE slug = p_definition;
    PERFORM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug), p_column_names => p_columns);
    EXECUTE format('UPDATE public.import_job SET empty_cells = %L WHERE slug = %L', p_empty_cells, p_slug);
END $$;

-- A legal unit's values from 2025-01-01 on.
CREATE FUNCTION pg_temp.lu(p_tax_ident text)
RETURNS TABLE (valid_from date, name text, birth_date date, sector text, unit_size text, status text)
LANGUAGE sql AS $$
    SELECT lu.valid_from, lu.name, lu.birth_date, s.code, us.code, st.code
      FROM public.legal_unit AS lu
      JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id AND ei.ident = p_tax_ident
      LEFT JOIN public.sector AS s ON s.id = lu.sector_id
      LEFT JOIN public.unit_size AS us ON us.id = lu.unit_size_id
      LEFT JOIN public.status AS st ON st.id = lu.status_id
     WHERE lu.valid_until > '2025-01-01'
     ORDER BY lu.valid_from;
$$;

-- An establishment's values and its physical location from 2025-01-01 on.
CREATE FUNCTION pg_temp.es(p_tax_ident text)
RETURNS TABLE (valid_from date, name text, unit_size text, status text, postcode text, latitude numeric, longitude numeric)
LANGUAGE sql AS $$
    SELECT es.valid_from, es.name, us.code, st.code, l.postcode::text, l.latitude, l.longitude
      FROM public.establishment AS es
      JOIN public.external_ident AS ei ON ei.establishment_id = es.id AND ei.ident = p_tax_ident
      LEFT JOIN public.unit_size AS us ON us.id = es.unit_size_id
      LEFT JOIN public.status AS st ON st.id = es.status_id
      LEFT JOIN public.location AS l ON l.establishment_id = es.id AND l.type = 'physical'
       AND l.valid_from <= es.valid_from AND es.valid_from < l.valid_until
     WHERE es.valid_until > '2025-01-01'
     ORDER BY es.valid_from;
$$;

-- Two legal units and an establishment of each, from 2024-01-01, every value filled; status passive.
SELECT pg_temp.new_job('import_435_lu', 'legal_unit_job_provided', '2024-01-01',
       ARRAY['tax_ident', 'name', 'birth_date', 'sector_code', 'unit_size_code', 'status_code'], 'patch');
INSERT INTO public.import_435_lu_upload (tax_ident, name, birth_date, sector_code, unit_size_code, status_code) VALUES
    ('435000001', 'Patch unit', '2000-01-01', '1110', 'sml', 'passive'),
    ('435000002', 'Upsert unit', '2000-01-01', '1110', 'sml', 'passive');
CALL worker.process_tasks(p_queue => 'import');
SELECT pg_temp.new_job('import_435_es', 'establishment_for_lu_job_provided', '2024-01-01',
       ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'unit_size_code', 'status_code', 'physical_postcode', 'physical_region_code', 'latitude', 'longitude'], 'patch');
INSERT INTO public.import_435_es_upload (tax_ident, legal_unit_tax_ident, name, unit_size_code, status_code, physical_postcode, physical_region_code, latitude, longitude) VALUES
    ('435000101', '435000001', 'Patch place', 'sml', 'passive', '4770', '42', '58.100000', '8.200000'),
    ('435000102', '435000002', 'Upsert place', 'sml', 'passive', '4770', '42', '58.100000', '8.200000');
CALL worker.process_tasks(p_queue => 'import');

\echo "435.1 the job's answer is one word for the whole job, patch by default; its definition holds the default"
SELECT d.slug, d.empty_cells AS definition_default
  FROM public.import_definition AS d WHERE d.slug IN ('legal_unit_job_provided', 'establishment_for_lu_job_provided') ORDER BY d.slug;
SELECT slug, empty_cells FROM public.import_job WHERE slug IN ('import_435_lu', 'import_435_es') ORDER BY slug;

\echo "435.2 a file of identifier, unit size and a blank sector, from 2025-01-01; no birth date, name or status column"
-- Files that only change units that exist use update-only definitions from here on (a file without
-- a name, or an establishment's legal unit, cannot create units: dbmsxy rule 3).
-- The shipped definition is configured as a migration would (postgres): admin.shipped_row_guard keeps users to enabled.
INSERT INTO pg_temp.test_435_strategy VALUES ('update_only');
SELECT pg_temp.new_job('import_435_lu_patch', 'legal_unit_job_provided', '2025-01-01', ARRAY['tax_ident', 'sector_code', 'unit_size_code'], 'patch');
INSERT INTO public.import_435_lu_patch_upload (tax_ident, sector_code, unit_size_code) VALUES ('435000001', '', 'lrg');
SELECT pg_temp.new_job('import_435_lu_upsert', 'legal_unit_job_provided', '2025-01-01', ARRAY['tax_ident', 'sector_code', 'unit_size_code'], 'upsert');
INSERT INTO public.import_435_lu_upsert_upload (tax_ident, sector_code, unit_size_code) VALUES ('435000002', '', 'lrg');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count, empty_cells_cleared_count FROM public.import_job WHERE slug IN ('import_435_lu_patch', 'import_435_lu_upsert') ORDER BY slug;
\echo "      patch: size lrg, the blank sector keeps 1110; name, birth date and status (absent) keep"
SELECT * FROM pg_temp.lu('435000001');
\echo "      upsert: size lrg, the blank sector cleared; name, birth date and status (absent) keep"
SELECT * FROM pg_temp.lu('435000002');

\echo "435.3 an establishment and its location: unit size and a blank postcode and latitude/longitude"
SELECT pg_temp.new_job('import_435_es_patch', 'establishment_for_lu_job_provided', '2025-01-01', ARRAY['tax_ident', 'unit_size_code', 'physical_postcode', 'latitude', 'longitude'], 'patch');
INSERT INTO public.import_435_es_patch_upload (tax_ident, unit_size_code, physical_postcode, latitude, longitude) VALUES ('435000101', 'lrg', '', '', '');
SELECT pg_temp.new_job('import_435_es_upsert', 'establishment_for_lu_job_provided', '2025-01-01', ARRAY['tax_ident', 'unit_size_code', 'physical_postcode', 'latitude', 'longitude'], 'upsert');
INSERT INTO public.import_435_es_upsert_upload (tax_ident, unit_size_code, physical_postcode, latitude, longitude) VALUES ('435000102', 'lrg', '', '', '');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count, empty_cells_cleared_count FROM public.import_job WHERE slug IN ('import_435_es_patch', 'import_435_es_upsert') ORDER BY slug;
\echo "      patch: size lrg; postcode and coordinates keep; name and status (absent) keep"
SELECT * FROM pg_temp.es('435000101');
\echo "      upsert: size lrg; postcode and coordinates cleared; name and status (absent) keep"
SELECT * FROM pg_temp.es('435000102');

\echo "435.4 under upsert a blank name cannot empty a unit's name: analysis refuses the row; under patch it keeps"
SELECT pg_temp.new_job('import_435_name_upsert', 'legal_unit_job_provided', '2025-06-01', ARRAY['tax_ident', 'name', 'unit_size_code'], 'upsert');
INSERT INTO public.import_435_name_upsert_upload (tax_ident, name, unit_size_code) VALUES ('435000002', '', 'med');
SELECT pg_temp.new_job('import_435_name_patch', 'legal_unit_job_provided', '2025-06-01', ARRAY['tax_ident', 'name', 'unit_size_code'], 'patch');
INSERT INTO public.import_435_name_patch_upload (tax_ident, name, unit_size_code) VALUES ('435000001', '', 'med');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count FROM public.import_job WHERE slug IN ('import_435_name_upsert', 'import_435_name_patch') ORDER BY slug;
SELECT errors FROM public.import_435_name_upsert_data;
SELECT * FROM pg_temp.lu('435000001');
SELECT * FROM pg_temp.lu('435000002');

\echo "435.5 the same for an establishment: under upsert its blank name is refused, the stored name stays"
SELECT pg_temp.new_job('import_435_es_name_upsert', 'establishment_for_lu_job_provided', '2025-06-01', ARRAY['tax_ident', 'name', 'unit_size_code'], 'upsert');
INSERT INTO public.import_435_es_name_upsert_upload (tax_ident, name, unit_size_code) VALUES ('435000102', '', 'med');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count FROM public.import_job WHERE slug = 'import_435_es_name_upsert';
SELECT errors FROM public.import_435_es_name_upsert_data;
SELECT valid_from, name, unit_size FROM pg_temp.es('435000102');

\echo "435.6 a job created without an answer takes its definition's: here upsert"
-- The shipped definition is configured as a migration would (postgres): admin.shipped_row_guard keeps users to enabled.
RESET ROLE;
UPDATE public.import_definition SET empty_cells = 'upsert' WHERE slug = 'legal_unit_job_provided';
CALL test.set_user_from_email('test.admin@statbus.org');
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_435_from_definition', '2026-01-01', 'infinity', 'Test 435 from definition', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT slug, empty_cells FROM public.import_job WHERE slug = 'import_435_from_definition';

\echo "435.7 a status column: under upsert an empty status returns the unit to the default status (active),"
\echo "      as an insert without the column would, and the job counts it; under patch it keeps passive"
RESET ROLE;
UPDATE public.import_definition SET empty_cells = 'patch' WHERE slug = 'legal_unit_job_provided';
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT pg_temp.new_job('import_435_status_upsert', 'legal_unit_job_provided', '2025-09-01', ARRAY['tax_ident', 'status_code'], 'upsert');
INSERT INTO public.import_435_status_upsert_upload (tax_ident, status_code) VALUES ('435000002', '');
SELECT pg_temp.new_job('import_435_status_patch', 'legal_unit_job_provided', '2025-09-01', ARRAY['tax_ident', 'status_code'], 'patch');
INSERT INTO public.import_435_status_patch_upload (tax_ident, status_code) VALUES ('435000001', '');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count, empty_cells_cleared_count FROM public.import_job WHERE slug IN ('import_435_status_patch', 'import_435_status_upsert') ORDER BY slug;
SELECT valid_from, status FROM pg_temp.lu('435000001');
SELECT valid_from, status FROM pg_temp.lu('435000002');

\echo "435.8 a file without a status column, from before the unit existed: the stretch the merge adds takes"
\echo "      the default status (the column default), the stored stretches keep passive; under patch and upsert"
UPDATE pg_temp.test_435_strategy SET strategy = 'insert_or_update' WHERE true;
SELECT pg_temp.new_job('import_435_before_patch', 'legal_unit_job_provided', '2023-01-01', ARRAY['tax_ident', 'name'], 'patch');
INSERT INTO public.import_435_before_patch_upload (tax_ident, name) VALUES ('435000001', 'Patch unit');
SELECT pg_temp.new_job('import_435_before_upsert', 'legal_unit_job_provided', '2023-01-01', ARRAY['tax_ident', 'name'], 'upsert');
INSERT INTO public.import_435_before_upsert_upload (tax_ident, name) VALUES ('435000002', 'Upsert unit');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count FROM public.import_job WHERE slug IN ('import_435_before_patch', 'import_435_before_upsert') ORDER BY slug;
SELECT lu.valid_from, lu.valid_until, st.code AS status
  FROM public.legal_unit AS lu
  JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id AND ei.ident = '435000001'
  JOIN public.status AS st ON st.id = lu.status_id
 ORDER BY lu.valid_from;

\echo "435.9 an unknown code: under upsert the row is refused, naming the code, so an empty value never clears"
\echo "      the stored one by a typo; under patch it is a warning and the stored value stays (owner 2026-12-01 22:02)"
UPDATE pg_temp.test_435_strategy SET strategy = 'update_only' WHERE true;
SELECT pg_temp.new_job('import_435_code_upsert', 'legal_unit_job_provided', '2026-03-01',
       ARRAY['tax_ident', 'sector_code', 'legal_form_code', 'unit_size_code', 'status_code', 'data_source_code'], 'upsert');
INSERT INTO public.import_435_code_upsert_upload (tax_ident, sector_code, legal_form_code, unit_size_code, status_code, data_source_code) VALUES
    ('435000001', 'XYZ', '', '', '', ''),
    ('435000002', '', 'NOFORM', 'HUGE', 'gone', 'nowhere');
SELECT pg_temp.new_job('import_435_code_patch', 'legal_unit_job_provided', '2026-03-01',
       ARRAY['tax_ident', 'sector_code', 'unit_size_code'], 'patch');
INSERT INTO public.import_435_code_patch_upload (tax_ident, sector_code, unit_size_code) VALUES ('435000001', 'XYZ', 'HUGE');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count FROM public.import_job WHERE slug IN ('import_435_code_patch', 'import_435_code_upsert') ORDER BY slug;
SELECT d.tax_ident_raw, d.state, d.action, d.errors, d.warnings
  FROM public.import_435_code_upsert_data AS d ORDER BY d.tax_ident_raw;
SELECT d.tax_ident_raw, d.state, d.action, d.errors, d.warnings
  FROM public.import_435_code_patch_data AS d ORDER BY d.tax_ident_raw;
SELECT * FROM pg_temp.lu('435000001');
SELECT * FROM pg_temp.lu('435000002');

\echo "435.10 the same for an establishment's region and activity category: under upsert an unknown code refuses"
\echo "       the row and the stored region stays; under patch it is a warning"
SELECT pg_temp.new_job('import_435_es_code_upsert', 'establishment_for_lu_job_provided', '2026-03-01',
       ARRAY['tax_ident', 'physical_region_code', 'primary_activity_category_code'], 'upsert');
INSERT INTO public.import_435_es_code_upsert_upload (tax_ident, physical_region_code, primary_activity_category_code) VALUES
    ('435000101', '99X', ''),
    ('435000102', '', '99.999');
SELECT pg_temp.new_job('import_435_es_code_patch', 'establishment_for_lu_job_provided', '2026-03-01',
       ARRAY['tax_ident', 'physical_region_code'], 'patch');
INSERT INTO public.import_435_es_code_patch_upload (tax_ident, physical_region_code) VALUES ('435000101', '99X');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count FROM public.import_job WHERE slug IN ('import_435_es_code_patch', 'import_435_es_code_upsert') ORDER BY slug;
SELECT d.tax_ident_raw, d.state, d.action, d.errors, d.warnings
  FROM public.import_435_es_code_upsert_data AS d ORDER BY d.tax_ident_raw;
SELECT d.tax_ident_raw, d.state, d.action, d.errors, d.warnings
  FROM public.import_435_es_code_patch_data AS d ORDER BY d.tax_ident_raw;
SELECT es.valid_from, r.code AS region
  FROM public.establishment AS es
  JOIN public.external_ident AS ei ON ei.establishment_id = es.id AND ei.ident = '435000101'
  JOIN public.location AS l ON l.establishment_id = es.id AND l.type = 'physical'
   AND l.valid_from <= es.valid_from AND es.valid_from < l.valid_until
  LEFT JOIN public.region AS r ON r.id = l.region_id
 WHERE es.valid_until > '2026-01-01'
 ORDER BY es.valid_from;

\echo "435.11 under upsert an empty region cell clears the stored region (and its region version) for the"
\echo "       row's period; the job finishes"
SELECT pg_temp.new_job('import_435_es_region_clear', 'establishment_for_lu_job_provided', '2026-06-01',
       ARRAY['tax_ident', 'physical_region_code'], 'upsert');
INSERT INTO public.import_435_es_region_clear_upload (tax_ident, physical_region_code) VALUES ('435000102', '');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count, error IS NULL AS no_job_error FROM public.import_job WHERE slug = 'import_435_es_region_clear';
SELECT l.valid_from, l.valid_until, r.code AS region, l.region_version_id IS NULL AS no_region_version
  FROM public.location AS l
  JOIN public.external_ident AS ei ON ei.establishment_id = l.establishment_id AND ei.ident = '435000102'
  LEFT JOIN public.region AS r ON r.id = l.region_id
 WHERE l.type = 'physical' AND l.valid_until > '2026-01-01'
 ORDER BY l.valid_from;

\echo "435.12 locations follow the owner's rules (2026-12-02 09:34): no country default, one merge per job"
CREATE FUNCTION pg_temp.loc(p_ident text, p_type public.location_type DEFAULT 'physical')
RETURNS TABLE (valid_from date, valid_until date, postcode text, region text, country text, latitude numeric)
LANGUAGE sql AS $$
    SELECT l.valid_from, l.valid_until, l.postcode::text, r.code::text, c.iso_2::text, l.latitude
      FROM public.location AS l
      JOIN public.external_ident AS ei ON ei.ident = p_ident
       AND (ei.establishment_id = l.establishment_id OR ei.legal_unit_id = l.legal_unit_id)
      LEFT JOIN public.region AS r ON r.id = l.region_id
      JOIN public.country AS c ON c.id = l.country_id
     WHERE l.type = p_type AND l.valid_until > '2026-01-01'
     ORDER BY l.valid_from;
$$;
-- One job, run at once; its rows' state and errors, keyed by tax_ident.
CREATE FUNCTION pg_temp.run(p_slug text, p_from date, p_columns text[], p_empty_cells text, p_values text)
RETURNS TABLE (slug text, job_state text, tax_ident text, row_state text, errors jsonb)
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM pg_temp.new_job(p_slug, 'establishment_for_lu_job_provided', p_from, p_columns, p_empty_cells);
    EXECUTE format('INSERT INTO public.%I (%s) VALUES %s', p_slug || '_upload', array_to_string(p_columns, ', '), p_values);
    CALL worker.process_tasks(p_queue => 'import');
    RETURN QUERY EXECUTE format(
        'SELECT j.slug, j.state::text, d.tax_ident_raw, d.state::text, d.errors - ''establishment'' FROM public.import_job AS j, public.%I AS d WHERE j.slug = %L ORDER BY d.tax_ident_raw',
        p_slug || '_data', p_slug);
END $$;

\echo "435.12a a foreign country and a postcode, the region emptied (Empty clears): the location moves abroad"
SELECT * FROM pg_temp.run('import_435_loc_abroad', '2026-07-01',
       ARRAY['tax_ident', 'physical_postcode', 'physical_region_code', 'physical_country_iso_2'], 'upsert',
       $v$('435000101', '11122', '', 'SE')$v$);
SELECT * FROM pg_temp.loc('435000101');

\echo "435.12b a file with neither a region nor a country column never touches the stored country: SE stays"
SELECT * FROM pg_temp.run('import_435_loc_postcode', '2026-07-15', ARRAY['tax_ident', 'physical_postcode'], 'patch',
       $v$('435000101', '11123')$v$);
SELECT * FROM pg_temp.loc('435000101');

\echo "435.12c a region for a location stored abroad needs the country too: refused without a country column,"
\echo "       and with an empty country cell under Empty keeps; the location stays"
SELECT * FROM pg_temp.run('import_435_loc_region_only', '2026-08-01', ARRAY['tax_ident', 'physical_region_code'], 'patch',
       $v$('435000101', '42')$v$);
SELECT * FROM pg_temp.run('import_435_loc_region_keep', '2026-08-01',
       ARRAY['tax_ident', 'physical_region_code', 'physical_country_iso_2'], 'patch', $v$('435000101', '42', '')$v$);
SELECT * FROM pg_temp.loc('435000101');

\echo "435.12d under Empty clears an empty country cell with a region: the country follows the region (NO)"
SELECT * FROM pg_temp.run('import_435_loc_home', '2026-08-15',
       ARRAY['tax_ident', 'physical_region_code', 'physical_country_iso_2'], 'upsert', $v$('435000101', '42', '')$v$);
SELECT * FROM pg_temp.loc('435000101');

\echo "435.12e under Empty clears an empty country and region while the postcode stays: refused, the country"
\echo "       can't be emptied; the location stays"
SELECT * FROM pg_temp.run('import_435_loc_no_country', '2026-08-20',
       ARRAY['tax_ident', 'physical_postcode', 'physical_region_code', 'physical_country_iso_2'], 'upsert',
       $v$('435000101', '5000', '', '')$v$);
SELECT * FROM pg_temp.loc('435000101');

\echo "435.12f under Empty clears a row that empties every column of the location removes it for the row's"
\echo "       period; under Empty keeps the same row keeps it"
SELECT * FROM pg_temp.run('import_435_loc_remove', '2026-09-01',
       ARRAY['tax_ident', 'physical_postcode', 'physical_region_code', 'physical_country_iso_2', 'latitude', 'longitude'], 'upsert',
       $v$('435000101', '', '', '', '', '')$v$);
SELECT * FROM pg_temp.run('import_435_loc_keep', '2026-09-01',
       ARRAY['tax_ident', 'physical_postcode', 'physical_region_code', 'physical_country_iso_2', 'latitude', 'longitude'], 'patch',
       $v$('435000102', '', '', '', '', '')$v$);
SELECT * FROM pg_temp.loc('435000101');
SELECT * FROM pg_temp.loc('435000102');

\echo "435.12g a postcode alone where the unit has no location for the row's period would add one, which needs"
\echo "       a region or a country: refused, naming the columns"
SELECT * FROM pg_temp.run('import_435_loc_new_postcode', '2026-10-01', ARRAY['tax_ident', 'physical_postcode'], 'patch',
       $v$('435000101', '4000')$v$);
SELECT * FROM pg_temp.loc('435000101');

\echo "435.12h a new location from a region alone takes the domestic country"
SELECT * FROM pg_temp.run('import_435_loc_new_region', '2026-10-01',
       ARRAY['tax_ident', 'physical_postcode', 'physical_region_code'], 'patch', $v$('435000101', '4000', '42')$v$);
SELECT * FROM pg_temp.loc('435000101');

ROLLBACK;
