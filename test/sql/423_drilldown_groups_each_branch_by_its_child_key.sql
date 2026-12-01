-- wxf4zm: public.statistical_unit_facet_drilldown groups each branch's facet rows by the child they
-- lie under and joins the children by equality, merges only non-empty summaries, and filters the
-- facet on its own arguments. The change is to the plan, not the answer: for every selection the
-- function returns the same jsonb as the definition before the change, kept here as a fixture.
BEGIN;

\i test/setup.sql

\echo "Test 423 (wxf4zm): the drilldown gives the same answer as before, branch by branch"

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

-- The definition before wxf4zm (migration 20261128151642's down), under a temporary name.
CREATE FUNCTION pg_temp.drilldown_before(unit_type statistical_unit_type DEFAULT 'enterprise'::statistical_unit_type, region_path ltree DEFAULT NULL::ltree, activity_category_path ltree DEFAULT NULL::ltree, sector_path ltree DEFAULT NULL::ltree, status_id integer DEFAULT NULL::integer, legal_form_id integer DEFAULT NULL::integer, country_id integer DEFAULT NULL::integer, valid_on date DEFAULT CURRENT_DATE)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
    -- Use a params intermediary to avoid conflicts
    -- between columns and parameters, leading to tautologies. i.e. 'sh.unit_type = unit_type' is always true.
    WITH params AS (
        SELECT unit_type AS param_unit_type
             , region_path AS param_region_path
             , activity_category_path AS param_activity_category_path
             , sector_path AS param_sector_path
             , status_id AS param_status_id
             , legal_form_id AS param_legal_form_id
             , country_id AS param_country_id
             , valid_on AS param_valid_on
    ), settings_activity_category_standard AS (
        SELECT activity_category_standard_id AS id FROM public.settings
    ),
    -- FINESSE: This function queries the pre-aggregated `statistical_unit_facet` table for a
    -- specific point in time (`valid_on`) to build a snapshot for UI drilldowns.
    -- The core temporal logic `suf.valid_from <= param_valid_on AND param_valid_on < suf.valid_until`
    -- correctly selects the single valid timeslice for the requested date, using the
    -- standard `[start, end)` interval convention.
    available_facet AS (
        SELECT suf.physical_region_path
             , suf.primary_activity_category_path
             , suf.sector_path
             , suf.legal_form_id
             , suf.physical_country_id
             , suf.status_id
             , count
             , stats_summary
        FROM public.statistical_unit_facet AS suf
           , params
        WHERE
            suf.valid_from <= param_valid_on AND param_valid_on < suf.valid_until
            AND (param_unit_type IS NULL OR suf.unit_type = param_unit_type)
            AND (
                param_region_path IS NULL
                OR suf.physical_region_path IS NOT NULL AND suf.physical_region_path OPERATOR(public.<@) param_region_path
            )
            AND (
                param_activity_category_path IS NULL
                OR suf.primary_activity_category_path IS NOT NULL AND suf.primary_activity_category_path OPERATOR(public.<@) param_activity_category_path
            )
            AND (
                param_sector_path IS NULL
                OR suf.sector_path IS NOT NULL AND suf.sector_path OPERATOR(public.<@) param_sector_path
            )
            AND (
                param_status_id IS NULL
                OR suf.status_id IS NOT NULL AND suf.status_id = param_status_id
            )
            AND (
                param_legal_form_id IS NULL
                OR suf.legal_form_id IS NOT NULL AND suf.legal_form_id = param_legal_form_id
            )
            AND (
                param_country_id IS NULL
                OR suf.physical_country_id IS NOT NULL AND suf.physical_country_id = param_country_id
            )
    ), available_facet_stats AS (
        SELECT COALESCE(SUM(af.count), 0) AS count
             , public.jsonb_stats_merge_agg(af.stats_summary) AS stats_summary
        FROM available_facet AS af
    ),
    breadcrumb_region AS (
        SELECT r.path
             , r.label
             , r.code
             , r.name
        FROM public.region AS r
        WHERE
            (   region_path IS NOT NULL
            AND r.path OPERATOR(public.@>) (region_path)
            )
        ORDER BY path
    ),
    available_region AS (
        SELECT r.path
             , r.label
             , r.code
             , r.name
        FROM public.region AS r
        WHERE
            (
                (region_path IS NULL AND r.path OPERATOR(public.~) '*{1}'::public.lquery)
            OR
                (region_path IS NOT NULL AND r.path OPERATOR(public.~) (region_path::text || '.*{1}')::public.lquery)
            )
        ORDER BY r.path
    ), aggregated_region_counts AS (
        SELECT ar.path
             , ar.label
             , ar.code
             , ar.name
             , COALESCE(SUM(suf.count), 0) AS count
             , public.jsonb_stats_merge_agg(suf.stats_summary) AS stats_summary
             , COALESCE(bool_or(true) FILTER (WHERE suf.physical_region_path OPERATOR(public.<>) ar.path), false) AS has_children
        FROM available_region AS ar
        LEFT JOIN available_facet AS suf ON suf.physical_region_path OPERATOR(public.<@) ar.path
        GROUP BY ar.path
               , ar.label
               , ar.code
               , ar.name
        ORDER BY ar.path
    ),
    breadcrumb_activity_category AS (
        SELECT ac.path
             , ac.label
             , ac.code
             , ac.name
        FROM
            public.activity_category AS ac
        WHERE ac.enabled
           AND ac.standard_id = (SELECT id FROM settings_activity_category_standard)
           AND
            (     activity_category_path IS NOT NULL
              AND ac.path OPERATOR(public.@>) activity_category_path
            )
        ORDER BY path
    ),
    available_activity_category AS (
        SELECT ac.path
             , ac.label
             , ac.code
             , ac.name
        FROM
            public.activity_category AS ac
        WHERE ac.enabled
           AND ac.standard_id = (SELECT id FROM settings_activity_category_standard)
           AND
            (
                (activity_category_path IS NULL AND ac.path OPERATOR(public.~) '*{1}'::public.lquery)
            OR
                (activity_category_path IS NOT NULL AND ac.path OPERATOR(public.~) (activity_category_path::text || '.*{1}')::public.lquery)
            )
        ORDER BY ac.path
    ),
    aggregated_activity_counts AS (
        SELECT aac.path
             , aac.label
             , aac.code
             , aac.name
             , COALESCE(SUM(suf.count), 0) AS count
             , public.jsonb_stats_merge_agg(suf.stats_summary) AS stats_summary
             , COALESCE(bool_or(true) FILTER (WHERE suf.primary_activity_category_path OPERATOR(public.<>) aac.path), false) AS has_children
        FROM
            available_activity_category AS aac
        LEFT JOIN available_facet AS suf ON suf.primary_activity_category_path OPERATOR(public.<@) aac.path
        GROUP BY aac.path
               , aac.label
               , aac.code
               , aac.name
        ORDER BY aac.path
    ),
    breadcrumb_sector AS (
        SELECT s.path
             , s.label
             , s.code
             , s.name
        FROM public.sector AS s
        WHERE
            (   sector_path IS NOT NULL
            AND s.path OPERATOR(public.@>) (sector_path)
            )
        ORDER BY s.path
    ),
    available_sector AS (
        SELECT "as".path
             , "as".label
             , "as".code
             , "as".name
        FROM public.sector AS "as"
        WHERE
            (
                (sector_path IS NULL AND "as".path OPERATOR(public.~) '*{1}'::public.lquery)
            OR
                (sector_path IS NOT NULL AND "as".path OPERATOR(public.~) (sector_path::text || '.*{1}')::public.lquery)
            )
        ORDER BY "as".path
    ), aggregated_sector_counts AS (
        SELECT "as".path
             , "as".label
             , "as".code
             , "as".name
             , COALESCE(SUM(suf.count), 0) AS count
             , public.jsonb_stats_merge_agg(suf.stats_summary) AS stats_summary
             , COALESCE(bool_or(true) FILTER (WHERE suf.sector_path OPERATOR(public.<>) "as".path), false) AS has_children
        FROM available_sector AS "as"
        LEFT JOIN available_facet AS suf ON suf.sector_path OPERATOR(public.<@) "as".path
        GROUP BY "as".path
               , "as".label
               , "as".code
               , "as".name
        ORDER BY "as".path
    ),
    breadcrumb_status AS (
        SELECT s.id
             , s.code
             , s.name
        FROM public.status AS s
        WHERE
            (   status_id IS NOT NULL
            AND s.id = status_id
            )
        ORDER BY s.id
    ),
    available_status AS (
        SELECT s.id
             , s.code
             , s.name
             , s.priority
        FROM public.status AS s
        -- Every status is available, unless one is selected.
        WHERE status_id IS NULL
        ORDER BY s.priority
    ),
    aggregated_status_counts AS (
        SELECT s.id
             , s.code
             , s.name
             , COALESCE(SUM(suf.count), 0) AS count
             , public.jsonb_stats_merge_agg(suf.stats_summary) AS stats_summary
             , false AS has_children
        FROM available_status AS s
        LEFT JOIN available_facet AS suf ON suf.status_id = s.id
        GROUP BY s.id
               , s.code
               , s.name
               , s.priority
        ORDER BY s.priority
    ),
    breadcrumb_legal_form AS (
        SELECT lf.id
             , lf.code
             , lf.name
        FROM public.legal_form AS lf
        WHERE
            (   legal_form_id IS NOT NULL
            AND lf.id = legal_form_id
            )
        ORDER BY lf.id
    ),
    available_legal_form AS (
        SELECT lf.id
             , lf.code
             , lf.name
        FROM public.legal_form AS lf
        -- Every sector is available, unless one is selected.
        WHERE legal_form_id IS NULL
        ORDER BY lf.name
    ), aggregated_legal_form_counts AS (
        SELECT lf.id
             , lf.code
             , lf.name
             , COALESCE(SUM(suf.count), 0) AS count
             , public.jsonb_stats_merge_agg(suf.stats_summary) AS stats_summary
             , false AS has_children
        FROM available_legal_form AS lf
        LEFT JOIN available_facet AS suf ON suf.legal_form_id = lf.id
        GROUP BY lf.id
               , lf.code
               , lf.name
        ORDER BY lf.name
    ),
    breadcrumb_physical_country AS (
        SELECT pc.id
             , pc.iso_2
             , pc.name
        FROM public.country AS pc
        WHERE
            (   country_id IS NOT NULL
            AND pc.id = country_id
            )
        ORDER BY pc.iso_2
    ),
    available_physical_country AS (
        SELECT pc.id
             , pc.iso_2
             , pc.name
        FROM public.country AS pc
        -- Every country is available, unless one is selected.
        WHERE country_id IS NULL
        ORDER BY pc.name
    ), aggregated_physical_country_counts AS (
        SELECT pc.id
             , pc.iso_2
             , pc.name
             , COALESCE(SUM(suf.count), 0) AS count
             , public.jsonb_stats_merge_agg(suf.stats_summary) AS stats_summary
             , false AS has_children
        FROM available_physical_country AS pc
        LEFT JOIN available_facet AS suf ON suf.physical_country_id = pc.id
        GROUP BY pc.id
               , pc.iso_2
               , pc.name
        ORDER BY pc.name
    )
    SELECT
        jsonb_build_object(
          'unit_type', unit_type,
          'stats', (SELECT to_jsonb(source.*) FROM available_facet_stats AS source),
          'breadcrumb',jsonb_build_object(
            'region', (SELECT jsonb_agg(to_jsonb(source.*)) FROM breadcrumb_region AS source),
            'activity_category', (SELECT jsonb_agg(to_jsonb(source.*)) FROM breadcrumb_activity_category AS source),
            'sector', (SELECT jsonb_agg(to_jsonb(source.*)) FROM breadcrumb_sector AS source),
            'status', (SELECT jsonb_agg(to_jsonb(source.*)) FROM breadcrumb_status AS source),
            'legal_form', (SELECT jsonb_agg(to_jsonb(source.*)) FROM breadcrumb_legal_form AS source),
            'country', (SELECT jsonb_agg(to_jsonb(source.*)) FROM breadcrumb_physical_country AS source)
          ),
          'available',jsonb_build_object(
            'region', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_region_counts AS source WHERE count > 0),
            'activity_category', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_activity_counts AS source WHERE count > 0),
            'sector', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_sector_counts AS source WHERE count > 0),
            'status', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_status_counts AS source WHERE count > 0),
            'legal_form', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_legal_form_counts AS source WHERE count > 0),
            'country', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_physical_country_counts AS source WHERE count > 0)
          ),
          'filter',jsonb_build_object(
            'unit_type',param_unit_type,
            'region_path',param_region_path,
            'activity_category_path',param_activity_category_path,
            'sector_path',param_sector_path,
            'status_id',param_status_id,
            'legal_form_id',param_legal_form_id,
            'country_id',param_country_id,
            'valid_on',param_valid_on
          )
        )
    FROM params;
$function$
;

-- Selections drawn from the facet itself: the country level, a top region, a region below it and a
-- leaf, a top activity and one below it, a sector, a status with legal form and country, and a
-- region with an activity.
CREATE TEMP TABLE selection AS
WITH f AS (SELECT * FROM public.statistical_unit_facet WHERE unit_type = 'legal_unit')
SELECT 'country level' AS what, NULL::ltree AS region_path, NULL::ltree AS activity_category_path, NULL::ltree AS sector_path, NULL::int AS status_id, NULL::int AS legal_form_id, NULL::int AS country_id
UNION ALL SELECT 'a top region', (SELECT subpath(physical_region_path, 0, 1) FROM f WHERE nlevel(physical_region_path) > 0 ORDER BY 1 LIMIT 1), NULL, NULL, NULL, NULL, NULL
UNION ALL SELECT 'a region below the top', (SELECT subpath(physical_region_path, 0, 2) FROM f WHERE nlevel(physical_region_path) > 1 ORDER BY 1 LIMIT 1), NULL, NULL, NULL, NULL, NULL
UNION ALL SELECT 'a leaf region', (SELECT physical_region_path FROM f WHERE physical_region_path IS NOT NULL ORDER BY nlevel(physical_region_path) DESC, 1 LIMIT 1), NULL, NULL, NULL, NULL, NULL
UNION ALL SELECT 'a top activity', NULL, (SELECT subpath(primary_activity_category_path, 0, 1) FROM f WHERE nlevel(primary_activity_category_path) > 0 ORDER BY 1 LIMIT 1), NULL, NULL, NULL, NULL
UNION ALL SELECT 'an activity below the top', NULL, (SELECT subpath(primary_activity_category_path, 0, 2) FROM f WHERE nlevel(primary_activity_category_path) > 1 ORDER BY 1 LIMIT 1), NULL, NULL, NULL, NULL
UNION ALL SELECT 'a sector', NULL, NULL, (SELECT subpath(sector_path, 0, 1) FROM f WHERE nlevel(sector_path) > 0 ORDER BY 1 LIMIT 1), NULL, NULL, NULL
UNION ALL SELECT 'a status, legal form and country', NULL, NULL, NULL, (SELECT min(status_id) FROM f), (SELECT min(legal_form_id) FROM f), (SELECT min(physical_country_id) FROM f)
UNION ALL SELECT 'a region with an activity', (SELECT subpath(physical_region_path, 0, 1) FROM f WHERE nlevel(physical_region_path) > 0 ORDER BY 1 LIMIT 1), (SELECT subpath(primary_activity_category_path, 0, 1) FROM f WHERE nlevel(primary_activity_category_path) > 0 ORDER BY 1 LIMIT 1), NULL, NULL, NULL, NULL;

CREATE TEMP TABLE answer AS
SELECT s.what, t.unit_type, d.valid_on,
       public.statistical_unit_facet_drilldown(unit_type => t.unit_type, region_path => s.region_path, activity_category_path => s.activity_category_path, sector_path => s.sector_path, status_id => s.status_id, legal_form_id => s.legal_form_id, country_id => s.country_id, valid_on => d.valid_on) AS now,
       pg_temp.drilldown_before(unit_type => t.unit_type, region_path => s.region_path, activity_category_path => s.activity_category_path, sector_path => s.sector_path, status_id => s.status_id, legal_form_id => s.legal_form_id, country_id => s.country_id, valid_on => d.valid_on) AS before
FROM selection AS s
CROSS JOIN (VALUES ('enterprise'::public.statistical_unit_type), ('legal_unit'), ('establishment')) AS t(unit_type)
CROSS JOIN (VALUES ('2020-01-01'::date), ('2024-12-31'::date), ('2026-01-01'::date)) AS d(valid_on);

\echo "423.1 every selection was found in the demo facet"
SELECT what, region_path, activity_category_path, sector_path, status_id IS NOT NULL AS has_status,
       region_path IS NOT NULL OR activity_category_path IS NOT NULL OR sector_path IS NOT NULL OR status_id IS NOT NULL OR what = 'country level' AS selection_found
FROM selection ORDER BY what;

\echo "423.2 for each selection, unit type and date the drilldown returns the same jsonb as before"
SELECT what, unit_type, valid_on,
       (now->'stats'->>'count')::int AS units,
       jsonb_array_length(CASE jsonb_typeof(now->'available'->'region') WHEN 'array' THEN now->'available'->'region' ELSE '[]' END) AS regions,
       jsonb_array_length(CASE jsonb_typeof(now->'available'->'activity_category') WHEN 'array' THEN now->'available'->'activity_category' ELSE '[]' END) AS activities,
       now = before AS same_as_before
FROM answer ORDER BY what, unit_type, valid_on;

\echo "423.3 every branch, breadcrumb and filter that differs (none)"
SELECT a.what, a.unit_type, a.valid_on, k.key
FROM answer AS a, LATERAL jsonb_each(a.before) AS k(key, value)
WHERE k.value IS DISTINCT FROM a.now->k.key;

ROLLBACK;
