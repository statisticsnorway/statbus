BEGIN;

\i test/setup.sql

-- 8rjgej: a country that started without region kinds has units on its code for no region (99
-- Uoppgitt) stored as a regular region. Marking that code missing is refused while units use it
-- (admin.region_missing_is_unused), and the refusal names the step that makes it possible:
-- public.region_release_units moves those units to no region, in the domestic country, recorded
-- in their history. Then the code can become missing.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

SET client_min_messages TO warning;

-- The country started simple: 99 and 99.99 are regular regions.
\copy public.region_upload(path,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
99,regular
99.99,regular
\.

INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, default_data_source_code, review)
SELECT id, 'import_479_on_99', '2024-01-01', 'infinity', 'nlr', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS accepted_columns FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_479_on_99'),
    p_column_names => ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_region_code', 'postal_address_part1', 'postal_region_code']);
INSERT INTO public.import_479_on_99_upload (tax_ident, name, physical_address_part1, physical_region_code, postal_address_part1, postal_region_code)
VALUES ('479000001', 'Unknown region, both addresses', 'Storgata 1', '99', 'Postboks 1', '99'),
       ('479000002', 'Unknown region, physical', 'Storgata 2', '99', NULL, NULL),
       ('479000003', 'On a regular region', 'Storgata 3', '0301', NULL, NULL);
CALL worker.process_tasks(p_queue => 'import');
SELECT state, imported_rows FROM public.import_job WHERE slug = 'import_479_on_99';

CREATE FUNCTION pg_temp.locations()
RETURNS TABLE (ident text, type public.location_type, region text, iso_2 text, edit_comment text) LANGUAGE sql AS $$
    SELECT ei.ident, l.type, r.code, c.iso_2, l.edit_comment
      FROM public.location AS l
      JOIN public.external_ident AS ei ON ei.legal_unit_id = l.legal_unit_id
      LEFT JOIN public.region AS r ON r.id = l.region_id
      LEFT JOIN public.country AS c ON c.id = l.country_id
     WHERE ei.ident LIKE '47900000%'
     ORDER BY ei.ident, l.type;
$$;
SELECT * FROM pg_temp.locations();

\echo "479.1 marking 99 missing is refused while units use it, naming the release step and the unit count"
SAVEPOINT refused;
\set ON_ERROR_STOP off
\copy public.region_upload(path,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
99,missing
\.
\set ON_ERROR_STOP on
ROLLBACK TO refused;
SELECT path, kind FROM public.region WHERE path = '99';

\echo "479.2 the release moves those units to no region in the domestic country, with an edit comment"
SELECT path, name, kind, public.region_unit_count(r) AS units FROM public.region AS r WHERE path = '99';
SELECT public.region_release_units('99') AS released_units;
SELECT * FROM pg_temp.locations();
SELECT path, public.region_unit_count(r) AS units FROM public.region AS r WHERE path = '99';

\echo "479.3 their history records it: the unit's version carries the release as its last edit"
CALL worker.process_tasks(p_queue => 'analytics');
SELECT su.external_idents->>'tax_ident' AS tax_ident, su.physical_region_code, su.postal_region_code,
       su.last_edit_comment, 1 = ANY (su.quality_check_ids) AS missing_region
  FROM public.statistical_unit AS su
 WHERE su.unit_type = 'legal_unit' AND su.external_idents->>'tax_ident' LIKE '47900000%'
 ORDER BY 1;

\echo "479.4 then 99 becomes missing"
\copy public.region_upload(path,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
99,missing
\.
SELECT path, kind FROM public.region WHERE path = '99';

\echo "479.5 a path not in the region list is refused by name"
SAVEPOINT unknown_path;
\set ON_ERROR_STOP off
SELECT public.region_release_units('98.77');
\set ON_ERROR_STOP on
ROLLBACK TO unknown_path;

ROLLBACK;
