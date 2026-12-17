BEGIN;

\i test/setup.sql

-- 5necw2: each region says what its code is (public.region_kind). regular: a region of the
-- country. auxiliary: a real code outside any region (continental shelf, sea areas, air space,
-- abroad), stored on the unit as its region. missing: the list's marker for no region (99
-- Uoppgitt); the import stores it as no region, so search, the map and the missing_region check
-- see a unit with no region and need no rule of their own. The region upload takes the kind from an
-- optional kind column; a file without it stores regular regions.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

SET client_min_messages TO warning;

\echo "469.1 A file without a kind column stores regular regions"
\copy public.region_upload(path,name) FROM stdin WITH (FORMAT csv, DELIMITER ',');
90,Kind test regular
\.
SELECT path, name, kind FROM public.region WHERE path = '90';

\echo "469.2 A file with a kind column stores regular, auxiliary and missing"
\copy public.region_upload(path,name,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
91,Kind test regular given,regular
23,Kontinentalsokkelen,auxiliary
23.99,"Sokkelen, uspesifisert",auxiliary
99,Uoppgitt,missing
99.99,Uoppgitt,missing
\.
SELECT path, code, name, kind FROM public.region WHERE path IN ('90', '91', '23', '23.99', '99', '99.99') ORDER BY path;

\echo "469.3 An empty kind keeps the stored one; the view returns the kind"
\copy public.region_upload(path,name,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
23,Kontinentalsokkelen,
\.
SELECT path, name, kind FROM public.region_upload WHERE path IN ('23', '99') ORDER BY path;

\echo "469.4 A kind that is not one of the three is refused"
SAVEPOINT bad_kind;
\copy public.region_upload(path,name,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
93,Bad kind,place
\.
ROLLBACK TO bad_kind;
SELECT count(*) AS regions_at_93 FROM public.region WHERE path = '93';

RESET client_min_messages;

CREATE FUNCTION pg_temp.new_job(p_slug text, p_empty_cells text, p_columns text[])
RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, default_data_source_code, review, empty_cells)
    SELECT id, p_slug, '2024-01-01', '2024-12-31', 'nlr', 'never', p_empty_cells::public.import_empty_cells
      FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
    SELECT count(*) FROM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
        p_column_names => p_columns);
$$;

CREATE FUNCTION pg_temp.locations(p_idents text[])
RETURNS TABLE (ident text, type public.location_type, region text, iso_2 text) LANGUAGE sql AS $$
    SELECT ei.ident, l.type, r.code, c.iso_2
      FROM public.location AS l
      JOIN public.external_ident AS ei ON ei.legal_unit_id = l.legal_unit_id
      LEFT JOIN public.region AS r ON r.id = l.region_id
      LEFT JOIN public.country AS c ON c.id = l.country_id
     WHERE ei.ident = ANY (p_idents)
     ORDER BY ei.ident, l.type;
$$;

-- No country column: the region gives the country, as for Norway's files.
SELECT pg_temp.new_job('import_469_keeps', 'patch',
       ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_region_code', 'postal_address_part1', 'postal_region_code']);
INSERT INTO public.import_469_keeps_upload (tax_ident, name, physical_address_part1, physical_region_code, postal_address_part1, postal_region_code)
VALUES ('469000001', 'On a regular region', 'Storgata 1', '0301', 'Postboks 1', '0301'),
       ('469000002', 'On the missing code 99', 'Storgata 2', '99', 'Postboks 2', '99'),
       ('469000003', 'On the missing code 99.99', 'Storgata 3', '9999', NULL, NULL),
       ('469000004', 'On the auxiliary shelf', 'Plattform 4', '2399', NULL, NULL),
       ('469000005', 'On a code not in the list', 'Storgata 5', 'XX', NULL, NULL);
CALL worker.process_tasks(p_queue => 'import');

\echo "469.5 A missing code is stored as no region in the domestic country, with the missing-region warning; an auxiliary code is the unit's region"
SELECT state, imported_rows FROM public.import_job WHERE slug = 'import_469_keeps';
SELECT tax_ident_raw, physical_region_code_raw, physical_region_id IS NOT NULL AS has_physical_region, postal_region_id IS NOT NULL AS has_postal_region,
       state, action, errors - 'context' AS errors, warnings
  FROM public.import_469_keeps_data ORDER BY row_id;
SELECT * FROM pg_temp.locations(ARRAY['469000001', '469000002', '469000003', '469000004', '469000005']);

CALL worker.process_tasks(p_queue => 'analytics');

\echo "469.6 The units on a missing code have no region and are listed by missing_region (1)"
SELECT su.external_idents->>'tax_ident' AS tax_ident, su.physical_region_code, 1 = ANY (su.quality_check_ids) AS missing_region
  FROM public.statistical_unit AS su
 WHERE su.unit_type = 'legal_unit' AND su.external_idents->>'tax_ident' LIKE '46900000%'
 ORDER BY 1;

\echo "469.7 Under Empty keeps a missing code keeps the stored region"
SELECT pg_temp.new_job('import_469_keeps_again', 'patch', ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_region_code']);
INSERT INTO public.import_469_keeps_again_upload (tax_ident, name, physical_address_part1, physical_region_code)
VALUES ('469000001', 'On a regular region', 'Storgata 1', '99');
CALL worker.process_tasks(p_queue => 'import');
SELECT state, imported_rows FROM public.import_job WHERE slug = 'import_469_keeps_again';
SELECT * FROM pg_temp.locations(ARRAY['469000001']);

\echo "469.8 Under Empty clears a missing code clears the stored region and keeps the domestic country"
SELECT pg_temp.new_job('import_469_clears', 'upsert', ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_region_code', 'physical_country_iso_2']);
INSERT INTO public.import_469_clears_upload (tax_ident, name, physical_address_part1, physical_region_code, physical_country_iso_2)
VALUES ('469000001', 'On a regular region', 'Storgata 1', '99', NULL);
CALL worker.process_tasks(p_queue => 'import');
SELECT state, imported_rows FROM public.import_job WHERE slug = 'import_469_clears';
SELECT row_id, state, action, errors - 'context' AS errors, warnings FROM public.import_469_clears_data ORDER BY row_id;
SELECT * FROM pg_temp.locations(ARRAY['469000001']);

\echo "469.9 A location can't name a region of kind missing"
SELECT id AS missing_region_id, version_id AS missing_region_version_id FROM public.region WHERE path = '99' \gset
SELECT l.id AS stored_location_id FROM public.location AS l
  JOIN public.external_ident AS ei ON ei.legal_unit_id = l.legal_unit_id
 WHERE ei.ident = '469000004' AND l.type = 'physical' \gset
SAVEPOINT location_on_missing;
\set ON_ERROR_STOP off
UPDATE public.location SET region_id = :missing_region_id, region_version_id = :missing_region_version_id WHERE id = :stored_location_id;
\set ON_ERROR_STOP on
ROLLBACK TO location_on_missing;
SELECT * FROM pg_temp.locations(ARRAY['469000004']);

\echo "469.10 A region a location names can't become missing; an unused one can"
SAVEPOINT used_region_missing;
\set ON_ERROR_STOP off
\copy public.region_upload(path,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
23.99,missing
\.
\set ON_ERROR_STOP on
ROLLBACK TO used_region_missing;
\copy public.region_upload(path,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
91,missing
\.
SELECT path, kind FROM public.region WHERE path IN ('23.99', '91') ORDER BY path;

ROLLBACK;
