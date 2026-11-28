-- Migration 20261128153804: drilldown computes only the facets a page asks for (4mbvvw)
BEGIN;

CREATE FUNCTION admin.drilldown_facets_checked(facets text[])
 RETURNS text[]
 LANGUAGE plpgsql
 IMMUTABLE
AS $drilldown_facets_checked$
DECLARE
    v_unknown text[];
BEGIN
    SELECT array_agg(f.name ORDER BY f.ordinality) INTO v_unknown
    FROM unnest(facets) WITH ORDINALITY AS f(name, ordinality)
    WHERE f.name IS NULL OR f.name <> ALL (ARRAY['region', 'activity_category', 'sector', 'status', 'legal_form', 'country']);
    IF v_unknown IS NOT NULL THEN
        RAISE EXCEPTION 'statistical_unit_facet_drilldown: unknown facet %; the facets are region, activity_category, sector, status, legal_form, country', v_unknown
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    RETURN facets;
END;
$drilldown_facets_checked$;

COMMENT ON FUNCTION admin.drilldown_facets_checked(text[]) IS
  'Returns the facets list given to public.statistical_unit_facet_drilldown unchanged when every name is one of its six facets (region, activity_category, sector, status, legal_form, country), and raises invalid_parameter_value (22023) naming the others: a misspelt facet is an error the caller sees, not a branch silently left out.';

-- The facets argument is a new parameter, so the 8-argument function is replaced by a 9-argument one.
DROP FUNCTION public.statistical_unit_facet_drilldown(statistical_unit_type, ltree, ltree, ltree, integer, integer, integer, date);

CREATE FUNCTION public.statistical_unit_facet_drilldown(unit_type statistical_unit_type DEFAULT 'enterprise'::statistical_unit_type, region_path ltree DEFAULT NULL::ltree, activity_category_path ltree DEFAULT NULL::ltree, sector_path ltree DEFAULT NULL::ltree, status_id integer DEFAULT NULL::integer, legal_form_id integer DEFAULT NULL::integer, country_id integer DEFAULT NULL::integer, valid_on date DEFAULT CURRENT_DATE, facets text[] DEFAULT NULL::text[])
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
    -- 4mbvvw: admin.drilldown_facets_checked raises 22023 for a name that is not a facet, before any
    -- work. A facet left out of the list is not computed: its branch's subquery has a filter on the
    -- argument alone, which the planner evaluates once, so the branch's CTE is never read.
    SELECT CASE WHEN admin.drilldown_facets_checked(statistical_unit_facet_drilldown.facets) IS NOT DISTINCT FROM statistical_unit_facet_drilldown.facets THEN (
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
        -- wxf4zm: the filter names the function's arguments directly rather than the params CTE,
        -- so the planner sees their values and reads a region or activity selection through the
        -- facet's GiST path indexes.
        FROM public.statistical_unit_facet AS suf
        WHERE
            suf.valid_from <= statistical_unit_facet_drilldown.valid_on AND statistical_unit_facet_drilldown.valid_on < suf.valid_until
            AND (statistical_unit_facet_drilldown.unit_type IS NULL OR suf.unit_type = statistical_unit_facet_drilldown.unit_type)
            AND (
                statistical_unit_facet_drilldown.region_path IS NULL
                OR suf.physical_region_path IS NOT NULL AND suf.physical_region_path OPERATOR(public.<@) statistical_unit_facet_drilldown.region_path
            )
            AND (
                statistical_unit_facet_drilldown.activity_category_path IS NULL
                OR suf.primary_activity_category_path IS NOT NULL AND suf.primary_activity_category_path OPERATOR(public.<@) statistical_unit_facet_drilldown.activity_category_path
            )
            AND (
                statistical_unit_facet_drilldown.sector_path IS NULL
                OR suf.sector_path IS NOT NULL AND suf.sector_path OPERATOR(public.<@) statistical_unit_facet_drilldown.sector_path
            )
            AND (
                statistical_unit_facet_drilldown.status_id IS NULL
                OR suf.status_id IS NOT NULL AND suf.status_id = statistical_unit_facet_drilldown.status_id
            )
            AND (
                statistical_unit_facet_drilldown.legal_form_id IS NULL
                OR suf.legal_form_id IS NOT NULL AND suf.legal_form_id = statistical_unit_facet_drilldown.legal_form_id
            )
            AND (
                statistical_unit_facet_drilldown.country_id IS NULL
                OR suf.physical_country_id IS NOT NULL AND suf.physical_country_id = statistical_unit_facet_drilldown.country_id
            )
    ), available_facet_stats AS (
        -- wxf4zm: every merge below skips the empty summary {"type": "stats_agg"}, the identity of
        -- jsonb_stats_merge_agg (about 80 % of facet rows), and puts it back where nothing was merged.
        SELECT COALESCE(SUM(af.count), 0) AS count
             , COALESCE(public.jsonb_stats_merge_agg(af.stats_summary) FILTER (WHERE af.stats_summary <> '{"type": "stats_agg"}'::jsonb), '{"type": "stats_agg"}'::jsonb) AS stats_summary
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
    ),
    -- wxf4zm: each branch first groups the facet rows by the child they lie under (the path cut to
    -- one level below the selection), then joins the children by equality. Joining every child to
    -- every facet row by <@ cost 0.8 s per branch on Norway.
    region_facet AS (
        SELECT subpath(af.physical_region_path, 0, COALESCE(nlevel(region_path), 0) + 1) AS path
             , SUM(af.count) AS count
             , public.jsonb_stats_merge_agg(af.stats_summary) FILTER (WHERE af.stats_summary <> '{"type": "stats_agg"}'::jsonb) AS stats_summary
             , bool_or(nlevel(af.physical_region_path) > COALESCE(nlevel(region_path), 0) + 1) AS has_children
        FROM available_facet AS af
        WHERE nlevel(af.physical_region_path) > COALESCE(nlevel(region_path), 0)
        GROUP BY 1
    ), aggregated_region_counts AS (
        SELECT ar.path
             , ar.label
             , ar.code
             , ar.name
             , COALESCE(rf.count, 0) AS count
             , COALESCE(rf.stats_summary, '{"type": "stats_agg"}'::jsonb) AS stats_summary
             , COALESCE(rf.has_children, false) AS has_children
        FROM available_region AS ar
        LEFT JOIN region_facet AS rf ON rf.path = ar.path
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
    activity_facet AS (
        SELECT subpath(af.primary_activity_category_path, 0, COALESCE(nlevel(activity_category_path), 0) + 1) AS path
             , SUM(af.count) AS count
             , public.jsonb_stats_merge_agg(af.stats_summary) FILTER (WHERE af.stats_summary <> '{"type": "stats_agg"}'::jsonb) AS stats_summary
             , bool_or(nlevel(af.primary_activity_category_path) > COALESCE(nlevel(activity_category_path), 0) + 1) AS has_children
        FROM available_facet AS af
        WHERE nlevel(af.primary_activity_category_path) > COALESCE(nlevel(activity_category_path), 0)
        GROUP BY 1
    ),
    aggregated_activity_counts AS (
        SELECT aac.path
             , aac.label
             , aac.code
             , aac.name
             , COALESCE(acf.count, 0) AS count
             , COALESCE(acf.stats_summary, '{"type": "stats_agg"}'::jsonb) AS stats_summary
             , COALESCE(acf.has_children, false) AS has_children
        FROM
            available_activity_category AS aac
        LEFT JOIN activity_facet AS acf ON acf.path = aac.path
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
    ), sector_facet AS (
        SELECT subpath(af.sector_path, 0, COALESCE(nlevel(statistical_unit_facet_drilldown.sector_path), 0) + 1) AS path
             , SUM(af.count) AS count
             , public.jsonb_stats_merge_agg(af.stats_summary) FILTER (WHERE af.stats_summary <> '{"type": "stats_agg"}'::jsonb) AS stats_summary
             , bool_or(nlevel(af.sector_path) > COALESCE(nlevel(statistical_unit_facet_drilldown.sector_path), 0) + 1) AS has_children
        FROM available_facet AS af
        WHERE nlevel(af.sector_path) > COALESCE(nlevel(statistical_unit_facet_drilldown.sector_path), 0)
        GROUP BY 1
    ), aggregated_sector_counts AS (
        SELECT "as".path
             , "as".label
             , "as".code
             , "as".name
             , COALESCE(sf.count, 0) AS count
             , COALESCE(sf.stats_summary, '{"type": "stats_agg"}'::jsonb) AS stats_summary
             , COALESCE(sf.has_children, false) AS has_children
        FROM available_sector AS "as"
        LEFT JOIN sector_facet AS sf ON sf.path = "as".path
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
             , COALESCE(public.jsonb_stats_merge_agg(suf.stats_summary) FILTER (WHERE suf.stats_summary <> '{"type": "stats_agg"}'::jsonb), '{"type": "stats_agg"}'::jsonb) AS stats_summary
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
             , COALESCE(public.jsonb_stats_merge_agg(suf.stats_summary) FILTER (WHERE suf.stats_summary <> '{"type": "stats_agg"}'::jsonb), '{"type": "stats_agg"}'::jsonb) AS stats_summary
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
             , COALESCE(public.jsonb_stats_merge_agg(suf.stats_summary) FILTER (WHERE suf.stats_summary <> '{"type": "stats_agg"}'::jsonb), '{"type": "stats_agg"}'::jsonb) AS stats_summary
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
            'region', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_region_counts AS source WHERE count > 0 AND (statistical_unit_facet_drilldown.facets IS NULL OR 'region' = ANY (statistical_unit_facet_drilldown.facets))),
            'activity_category', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_activity_counts AS source WHERE count > 0 AND (statistical_unit_facet_drilldown.facets IS NULL OR 'activity_category' = ANY (statistical_unit_facet_drilldown.facets))),
            'sector', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_sector_counts AS source WHERE count > 0 AND (statistical_unit_facet_drilldown.facets IS NULL OR 'sector' = ANY (statistical_unit_facet_drilldown.facets))),
            'status', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_status_counts AS source WHERE count > 0 AND (statistical_unit_facet_drilldown.facets IS NULL OR 'status' = ANY (statistical_unit_facet_drilldown.facets))),
            'legal_form', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_legal_form_counts AS source WHERE count > 0 AND (statistical_unit_facet_drilldown.facets IS NULL OR 'legal_form' = ANY (statistical_unit_facet_drilldown.facets))),
            'country', (SELECT jsonb_agg(to_jsonb(source.*)) FROM aggregated_physical_country_counts AS source WHERE count > 0 AND (statistical_unit_facet_drilldown.facets IS NULL OR 'country' = ANY (statistical_unit_facet_drilldown.facets)))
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
    FROM params
    ) END;
$function$
;

COMMENT ON FUNCTION public.statistical_unit_facet_drilldown(statistical_unit_type, ltree, ltree, ltree, integer, integer, integer, date, text[]) IS
  'The Reports drilldown for one unit type at one date (valid_on), under the given filters: the total (stats), the path to each filter (breadcrumb), and for each facet the children of the selection with their unit count and merged stats_summary (available). facets names the available branches to compute (region, activity_category, sector, status, legal_form, country); NULL computes all six. A facet left out is not computed and its branch is null; stats and breadcrumb are always given. An unknown name raises 22023 (admin.drilldown_facets_checked).';

END;
