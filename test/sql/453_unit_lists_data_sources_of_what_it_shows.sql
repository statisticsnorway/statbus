BEGIN;

\i test/setup.sql

-- wv4pmt: a unit lists the data source of each value it shows. Its own values (unit, activities,
-- locations, contact, statistics) bring their own sources; a statistic rolled up from establishments
-- into a legal unit, or from legal units and establishments into an enterprise, brings the sources of
-- the statistic values that went in (under 'max' every value considered counts); what an enterprise
-- shows from its primary legal unit (name, activity, sector, address) brings those values' sources.
--
-- Fixture, one enterprise EN-DS:
--   LU-DS-1  primary, unit/activity/location/contact from nlr, own employees from nlr
--     ES-DS-STATS  unit from census, employees from survey             -> LU-DS-1 lists nlr, survey
--     ES-DS-NAME   unit and address from census, no statistics          -> its census is not listed above it
--   LU-DS-2  unit from other, employees from mi                          -> EN-DS lists mi, not other
-- and enterprise EN-MAX: LU-MAX own turnover 100 from ntr, ES-MAX turnover 5 from survey, turnover
-- taken by max                                                         -> LU-MAX and EN-MAX list ntr, survey

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/demo/getting-started.sql
\o
\set ECHO all

SELECT id AS user_id FROM auth.user LIMIT 1 \gset
SELECT id AS active_id FROM public.status WHERE code = 'active' LIMIT 1 \gset
SELECT id AS employees_id FROM public.stat_definition WHERE code = 'employees' \gset
SELECT id AS turnover_id FROM public.stat_definition WHERE code = 'turnover' \gset
SELECT country_id FROM public.settings \gset
SELECT id AS activity_category_id FROM public.activity_category_enabled ORDER BY path LIMIT 1 \gset
CREATE TEMP TABLE ds ON COMMIT DROP AS SELECT code, id FROM public.data_source;

UPDATE public.stat_definition SET lu_es_rollup = 'max' WHERE code = 'turnover';

INSERT INTO public.enterprise (short_name, edit_by_user_id, edit_comment)
VALUES ('EN-DS', :user_id, 'wv4pmt'), ('EN-MAX', :user_id, 'wv4pmt');

INSERT INTO public.legal_unit (valid_from, name, enterprise_id, primary_for_enterprise, status_id, data_source_id, edit_by_user_id, edit_comment)
SELECT '2024-01-01'::date, v.name, en.id, v.is_primary, :active_id, ds.id, :user_id, 'wv4pmt'
FROM (VALUES ('LU-DS-1', 'EN-DS', true, 'nlr'), ('LU-DS-2', 'EN-DS', false, 'other'), ('LU-MAX', 'EN-MAX', true, 'ntr'))
     AS v(name, enterprise, is_primary, source)
JOIN public.enterprise AS en ON en.short_name = v.enterprise
JOIN ds ON ds.code = v.source;

INSERT INTO public.establishment (valid_from, name, legal_unit_id, primary_for_legal_unit, status_id, data_source_id, edit_by_user_id, edit_comment)
SELECT '2024-01-01'::date, v.name, lu.id, v.is_primary, :active_id, ds.id, :user_id, 'wv4pmt'
FROM (VALUES ('ES-DS-STATS', 'LU-DS-1', true), ('ES-DS-NAME', 'LU-DS-1', false), ('ES-MAX', 'LU-MAX', true))
     AS v(name, legal_unit, is_primary)
JOIN public.legal_unit AS lu ON lu.name = v.legal_unit
JOIN ds ON ds.code = 'census';

INSERT INTO public.activity (valid_from, type, category_id, legal_unit_id, data_source_id, edit_by_user_id)
SELECT '2024-01-01'::date, 'primary', :activity_category_id, lu.id, ds.id, :user_id
FROM public.legal_unit AS lu JOIN ds ON ds.code = 'nlr' WHERE lu.name = 'LU-DS-1';

INSERT INTO public.location (valid_from, type, address_part1, country_id, legal_unit_id, establishment_id, data_source_id, edit_by_user_id)
SELECT '2024-01-01'::date, 'physical'::public.location_type, 'Street 1', :country_id, lu.id, NULL, ds.id, :user_id
FROM public.legal_unit AS lu JOIN ds ON ds.code = 'nlr' WHERE lu.name = 'LU-DS-1'
UNION ALL
SELECT '2024-01-01'::date, 'physical'::public.location_type, 'Street 2', :country_id, NULL, es.id, ds.id, :user_id
FROM public.establishment AS es JOIN ds ON ds.code = 'census' WHERE es.name = 'ES-DS-NAME';

INSERT INTO public.contact (valid_from, web_address, legal_unit_id, data_source_id, edit_by_user_id)
SELECT '2024-01-01'::date, 'https://lu-ds-1.example', lu.id, ds.id, :user_id
FROM public.legal_unit AS lu JOIN ds ON ds.code = 'nlr' WHERE lu.name = 'LU-DS-1';

INSERT INTO public.stat_for_unit (stat_definition_id, valid_from, legal_unit_id, establishment_id, value_int, value_float, data_source_id, edit_by_user_id)
SELECT :employees_id, '2024-01-01'::date, lu.id, NULL::integer, 10, NULL::double precision, ds.id, :user_id
FROM public.legal_unit AS lu JOIN ds ON ds.code = 'nlr' WHERE lu.name = 'LU-DS-1'
UNION ALL
SELECT :employees_id, '2024-01-01'::date, NULL, es.id, 3, NULL, ds.id, :user_id
FROM public.establishment AS es JOIN ds ON ds.code = 'survey' WHERE es.name = 'ES-DS-STATS'
UNION ALL
SELECT :employees_id, '2024-01-01'::date, lu.id, NULL, 7, NULL, ds.id, :user_id
FROM public.legal_unit AS lu JOIN ds ON ds.code = 'mi' WHERE lu.name = 'LU-DS-2'
UNION ALL
SELECT :turnover_id, '2024-01-01'::date, lu.id, NULL, NULL, 100, ds.id, :user_id
FROM public.legal_unit AS lu JOIN ds ON ds.code = 'ntr' WHERE lu.name = 'LU-MAX'
UNION ALL
SELECT :turnover_id, '2024-01-01'::date, NULL, es.id, NULL, 5, ds.id, :user_id
FROM public.establishment AS es JOIN ds ON ds.code = 'survey' WHERE es.name = 'ES-MAX';

CALL worker.process_tasks(p_queue => 'analytics');

CREATE TEMP VIEW unit_sources AS
SELECT su.unit_type, su.name, en.short_name AS enterprise, su.data_source_codes,
       (su.stats_summary->'employees'->>'sum')::int AS employees,
       (su.stats_summary->'turnover'->>'sum')::numeric AS turnover
FROM public.statistical_unit AS su
LEFT JOIN public.enterprise AS en ON su.unit_type = 'enterprise' AND en.id = su.unit_id
WHERE su.name IN ('LU-DS-1', 'LU-DS-2', 'ES-DS-STATS', 'ES-DS-NAME', 'LU-MAX', 'ES-MAX')
   OR en.short_name IN ('EN-DS', 'EN-MAX');

\echo
\echo "453.1 a legal unit lists its own sources and those of the statistics its establishments add:"
\echo "      LU-DS-1 nlr and survey, not ES-DS-NAME's census; each establishment its own"
SELECT unit_type, name, data_source_codes, employees FROM unit_sources
WHERE enterprise IS NULL AND name LIKE '%-DS-%' ORDER BY unit_type, name;

\echo
\echo "453.2 the enterprise lists its primary legal unit's sources of what it shows (nlr) and those of every"
\echo "      statistic that rolls up (survey, mi), not LU-DS-2's own other nor ES-DS-NAME's census"
SELECT unit_type, enterprise, name, data_source_codes, employees FROM unit_sources WHERE enterprise = 'EN-DS';

\echo
\echo "453.3 turnover taken by max lists the sources of both values considered: ntr (100, taken) and survey (5)"
SELECT unit_type, name, enterprise, data_source_codes, turnover FROM unit_sources
WHERE name IN ('LU-MAX', 'ES-MAX') OR enterprise = 'EN-MAX' ORDER BY unit_type, name;

\echo
\echo "453.4 the enterprise view (full refresh) gives the sources the worker's partial refresh stored"
SELECT en.short_name, d.data_source_codes AS by_view, t.data_source_codes AS stored
FROM public.enterprise AS en
JOIN public.timeline_enterprise_def AS d ON d.unit_id = en.id
JOIN public.timeline_enterprise AS t ON t.unit_id = en.id AND t.valid_from = d.valid_from
WHERE en.short_name IN ('EN-DS', 'EN-MAX') ORDER BY en.short_name;

ROLLBACK;
