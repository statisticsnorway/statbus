-- 4mbvvw: public.statistical_unit_facet_drilldown computes only the facets the caller names. NULL
-- names all six, the answer every caller had before. A list returns exactly its branches, each with
-- the values of the full answer, and stats, breadcrumb and filter as in the full answer; the branches
-- left out are null. A name that is not a facet raises invalid_parameter_value (22023).
BEGIN;

\i test/setup.sql

\echo "Test 425 (4mbvvw): the drilldown computes only the facets a page asks for"

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/demo/getting-started.sql
\o
\set ECHO all

-- Units to count: the demo legal units and establishments with their source dates (as test 353).
\o /dev/null
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_423_lu', 'Test 423 demo legal units with source dates', 'Test 423 (wxf4zm)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
\copy public.import_423_lu_upload(tax_ident,stat_ident,name,valid_from,physical_address_part1,valid_to,postal_address_part1,postal_address_part2,physical_address_part2,physical_postcode,postal_postcode,physical_address_part3,physical_postplace,postal_address_part3,postal_postplace,phone_number,landline,mobile_number,fax_number,web_address,email_address,secondary_activity_category_code,latitude,longitude,altitude,birth_date,physical_region_code,postal_country_iso_2,physical_country_iso_2,primary_activity_category_code,legal_form_code,sector_code,employees,turnover,data_source_code,status_code,unit_size_code) FROM 'app/public/demo/legal_units_with_source_dates_demo.csv' WITH (FORMAT csv, DELIMITER ',', QUOTE '"', HEADER true);

INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_423_es', 'Test 423 demo formal establishments with source dates', 'Test 423 (wxf4zm)', 'never'
FROM public.import_definition WHERE slug = 'establishment_for_lu_source_dates';
\copy public.import_423_es_upload(tax_ident,stat_ident,name,physical_region_code,valid_from,valid_to,postal_country_iso_2,physical_country_iso_2,primary_activity_category_code,secondary_activity_category_code,employees,turnover,legal_unit_tax_ident,data_source_code,physical_address_part1,physical_address_part2,physical_address_part3,postal_address_part1,postal_address_part2,postal_address_part3,phone_number,mobile_number,landline,fax_number,web_address,email_address,latitude,longitude,altitude,birth_date,unit_size_code,status_code) FROM 'app/public/demo/formal_establishments_units_with_source_dates_demo.csv' WITH (FORMAT csv, DELIMITER ',', QUOTE '"', HEADER true);

INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_423_life', 'Test 423 death inside the record window', 'Test 423 (wxf4zm)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_423_life_upload(valid_from, valid_to, tax_ident, name, birth_date, death_date, physical_region_code) VALUES
    ('2023-01-01', 'infinity', '423000002', 'Dies inside its window', '2020-05-01', '2024-06-30', '225613');

CALL worker.process_tasks(p_queue => 'import');
CALL worker.process_tasks(p_queue => 'analytics');
\o

CREATE TEMP TABLE selection AS
WITH f AS (SELECT * FROM public.statistical_unit_facet WHERE unit_type = 'legal_unit')
SELECT 'country level' AS what, NULL::ltree AS region_path, NULL::ltree AS activity_category_path
UNION ALL SELECT 'a top region', (SELECT subpath(physical_region_path, 0, 1) FROM f WHERE nlevel(physical_region_path) > 0 ORDER BY 1 LIMIT 1), NULL
UNION ALL SELECT 'a region with an activity', (SELECT subpath(physical_region_path, 0, 1) FROM f WHERE nlevel(physical_region_path) > 0 ORDER BY 1 LIMIT 1), (SELECT subpath(primary_activity_category_path, 0, 1) FROM f WHERE nlevel(primary_activity_category_path) > 0 ORDER BY 1 LIMIT 1);

CREATE TEMP TABLE asked AS
SELECT s.what, t.unit_type, l.facets,
       public.statistical_unit_facet_drilldown(unit_type => t.unit_type, region_path => s.region_path, activity_category_path => s.activity_category_path, valid_on => '2026-01-01', facets => l.facets) AS answer,
       public.statistical_unit_facet_drilldown(unit_type => t.unit_type, region_path => s.region_path, activity_category_path => s.activity_category_path, valid_on => '2026-01-01') AS full_answer
FROM selection AS s
CROSS JOIN (VALUES ('enterprise'::public.statistical_unit_type), ('legal_unit'), ('establishment')) AS t(unit_type)
CROSS JOIN (VALUES (NULL::text[]), ('{region}'), ('{activity_category}'), ('{sector}'), ('{status}'), ('{legal_form}'), ('{country}'), ('{region,activity_category}'), ('{region,activity_category,sector,status,legal_form,country}')) AS l(facets);

\echo "425.1 facets NULL gives the same answer as the call that names no facets"
SELECT what, unit_type, answer = full_answer AS same_as_without_facets
FROM asked WHERE facets IS NULL ORDER BY what, unit_type;

\echo "425.2 a list computes exactly its branches, each equal to the full answer's, with stats, breadcrumb and filter as in the full answer"
SELECT what, unit_type, facets::text,
       (SELECT array_agg(k.key ORDER BY k.key) FROM jsonb_each(answer->'available') AS k(key, value) WHERE k.value <> 'null'::jsonb) AS branches_given,
       (SELECT array_agg(k.key ORDER BY k.key) FROM jsonb_each(full_answer->'available') AS k(key, value) WHERE k.value <> 'null'::jsonb AND k.key = ANY (facets)) AS branches_asked_with_units,
       (SELECT bool_and(answer->'available'->k = full_answer->'available'->k) FROM unnest(facets) AS k) AS asked_branches_equal_full,
       (SELECT bool_and(answer->'available'->k = 'null'::jsonb) FROM jsonb_object_keys(answer->'available') AS k WHERE k <> ALL (facets)) AS other_branches_null,
       answer - 'available' = full_answer - 'available' AS stats_breadcrumb_filter_equal_full
FROM asked WHERE facets IS NOT NULL ORDER BY what, unit_type, facets::text;

\echo "425.3 a name that is not a facet raises invalid_parameter_value naming it"
SAVEPOINT unknown_facet;
SELECT public.statistical_unit_facet_drilldown(unit_type => 'enterprise', valid_on => '2026-01-01', facets => '{region,activity}');
ROLLBACK TO SAVEPOINT unknown_facet;
DO $unknown_facet$
BEGIN
    PERFORM public.statistical_unit_facet_drilldown(unit_type => 'enterprise', valid_on => '2026-01-01', facets => '{region,activity}');
    RAISE EXCEPTION 'an unknown facet was accepted';
EXCEPTION WHEN invalid_parameter_value THEN
    RAISE NOTICE '425.3 SQLSTATE % : %', SQLSTATE, SQLERRM;
END;
$unknown_facet$;

ROLLBACK;
