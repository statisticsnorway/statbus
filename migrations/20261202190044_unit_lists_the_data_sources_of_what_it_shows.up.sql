-- wv4pmt: a unit lists the data source of each value it shows. Its own values (unit, activities, locations,
-- contact, statistics) bring their own; a statistic rolled up from establishments or legal units brings the
-- sources of the values that went in; an enterprise brings the sources of what it shows from its primary
-- legal unit (or primary establishment without one).
BEGIN;

CREATE FUNCTION public.stat_data_source_ids(legal_unit_ids integer[], establishment_ids integer[], valid_from date, valid_until date)
 RETURNS integer[]
 LANGUAGE sql
 STABLE
AS $stat_data_source_ids$
    SELECT array_agg(DISTINCT sfu.data_source_id ORDER BY sfu.data_source_id)
    FROM public.stat_for_unit AS sfu
    WHERE (sfu.legal_unit_id = ANY (stat_data_source_ids.legal_unit_ids) OR sfu.establishment_id = ANY (stat_data_source_ids.establishment_ids))
      AND sfu.data_source_id IS NOT NULL
      AND public.from_until_overlaps(stat_data_source_ids.valid_from, stat_data_source_ids.valid_until, sfu.valid_from, sfu.valid_until)
$stat_data_source_ids$;

COMMENT ON FUNCTION public.stat_data_source_ids(integer[], integer[], date, date) IS
'The data sources of the statistic values (stat_for_unit) of the given legal units and establishments over [valid_from, valid_until): what a unit''s rolled-up statistics bring to its data_source_ids (wv4pmt). The caller passes the units whose statistics go into its stats_summary, so under lu_es_rollup ''max'' every value considered counts.';

CREATE FUNCTION public.unit_value_data_source_ids(legal_unit_id integer, establishment_id integer, valid_from date, valid_until date)
 RETURNS integer[]
 LANGUAGE sql
 STABLE
AS $unit_value_data_source_ids$
    SELECT array_agg(DISTINCT v.data_source_id ORDER BY v.data_source_id)
    FROM (
        SELECT lu.data_source_id FROM public.legal_unit AS lu
         WHERE lu.id = unit_value_data_source_ids.legal_unit_id
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, lu.valid_from, lu.valid_until)
        UNION ALL
        SELECT es.data_source_id FROM public.establishment AS es
         WHERE es.id = unit_value_data_source_ids.establishment_id
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, es.valid_from, es.valid_until)
        UNION ALL
        SELECT a.data_source_id FROM public.activity AS a
         WHERE (a.legal_unit_id = unit_value_data_source_ids.legal_unit_id OR a.establishment_id = unit_value_data_source_ids.establishment_id)
           AND a.type IN ('primary', 'secondary')
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, a.valid_from, a.valid_until)
        UNION ALL
        SELECT l.data_source_id FROM public.location AS l
         WHERE (l.legal_unit_id = unit_value_data_source_ids.legal_unit_id OR l.establishment_id = unit_value_data_source_ids.establishment_id)
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, l.valid_from, l.valid_until)
        UNION ALL
        SELECT c.data_source_id FROM public.contact AS c
         WHERE (c.legal_unit_id = unit_value_data_source_ids.legal_unit_id OR c.establishment_id = unit_value_data_source_ids.establishment_id)
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, c.valid_from, c.valid_until)
    ) AS v
    WHERE v.data_source_id IS NOT NULL
$unit_value_data_source_ids$;

COMMENT ON FUNCTION public.unit_value_data_source_ids(integer, integer, date, date) IS
'The data sources of the values a legal unit or establishment shows over [valid_from, valid_until), statistics aside: the unit row (name, sector, legal form, status, size), its primary and secondary activity, its locations and its contact. An enterprise lists these for its primary legal unit, or its primary establishment without one (wv4pmt).';

CREATE FUNCTION public.data_source_codes(data_source_ids integer[])
 RETURNS text[]
 LANGUAGE sql
 STABLE
AS $data_source_codes$
    SELECT array_agg(ds.code::text ORDER BY ds.code)
    FROM public.data_source AS ds
    WHERE ds.id = ANY (data_source_codes.data_source_ids)
$data_source_codes$;

COMMENT ON FUNCTION public.data_source_codes(integer[]) IS
'The codes of the given data sources, in code order: the data_source_codes beside a timeline''s data_source_ids.';

CREATE OR REPLACE FUNCTION public.timeline_establishment_def_for(p_unit_ids integer[])
 RETURNS SETOF timeline_establishment
 LANGUAGE sql
 STABLE
AS $function$
 WITH establishment_stats AS (
         SELECT t_1.unit_id,
            t_1.valid_from,
            public.jsonb_stats_agg(sd.code::text, sfu.stat) FILTER (WHERE sd.code IS NOT NULL) AS stats
           FROM public.timesegments t_1
             JOIN public.stat_for_unit sfu ON sfu.establishment_id = t_1.unit_id AND public.from_until_overlaps(t_1.valid_from, t_1.valid_until, sfu.valid_from, sfu.valid_until)
             JOIN public.stat_definition sd ON sfu.stat_definition_id = sd.id
          WHERE t_1.unit_type = 'establishment'::public.statistical_unit_type AND (p_unit_ids IS NULL OR t_1.unit_id = ANY (p_unit_ids))
          GROUP BY t_1.unit_id, t_1.valid_from
        )
 SELECT t.unit_type,
    t.unit_id,
    t.valid_from,
    (t.valid_until - '1 day'::interval)::date AS valid_to,
    t.valid_until,
    es.name,
    es.birth_date,
    es.death_date,
    to_tsvector('simple'::regconfig, es.name::text) AS search,
    pa.category_id AS primary_activity_category_id,
    pac.path AS primary_activity_category_path,
    pac.code AS primary_activity_category_code,
    sa.category_id AS secondary_activity_category_id,
    sac.path AS secondary_activity_category_path,
    sac.code AS secondary_activity_category_code,
    NULLIF(array_remove(ARRAY[pac.path, sac.path], NULL::public.ltree), '{}'::public.ltree[]) AS activity_category_paths,
    s.id AS sector_id,
    s.path AS sector_path,
    s.code AS sector_code,
    s.name AS sector_name,
    COALESCE(ds.ids, ARRAY[]::integer[]) AS data_source_ids,
    COALESCE(ds.codes, ARRAY[]::text[]) AS data_source_codes,
    NULL::integer AS legal_form_id,
    NULL::text AS legal_form_code,
    NULL::text AS legal_form_name,
    phl.address_part1 AS physical_address_part1,
    phl.address_part2 AS physical_address_part2,
    phl.address_part3 AS physical_address_part3,
    phl.postcode AS physical_postcode,
    phl.postplace AS physical_postplace,
    phl.region_id AS physical_region_id,
    phr.path AS physical_region_path,
    phr.code AS physical_region_code,
    phl.country_id AS physical_country_id,
    phc.iso_2 AS physical_country_iso_2,
    phl.latitude,
    phl.longitude,
    phl.altitude,
    current_settings.country_id = phl.country_id AS domestic,
    pol.address_part1 AS postal_address_part1,
    pol.address_part2 AS postal_address_part2,
    pol.address_part3 AS postal_address_part3,
    pol.postcode AS postal_postcode,
    pol.postplace AS postal_postplace,
    pol.region_id AS postal_region_id,
    por.path AS postal_region_path,
    por.code AS postal_region_code,
    pol.country_id AS postal_country_id,
    poc.iso_2 AS postal_country_iso_2,
    c.web_address,
    c.email_address,
    c.phone_number,
    c.landline,
    c.mobile_number,
    c.fax_number,
    es.unit_size_id,
    us.code AS unit_size_code,
    es.status_id,
    st.code AS status_code,
    public.unit_counts_in(st.used_for_counting, es.valid_from, es.valid_until, es.birth_date, es.death_date, t.valid_from, t.valid_until) AS used_for_counting,
    last_edit.edit_comment AS last_edit_comment,
    last_edit.edit_by_user_id AS last_edit_by_user_id,
    last_edit.edit_at AS last_edit_at,
    es.legal_unit_id IS NOT NULL AS has_legal_unit,
    es.id AS establishment_id,
    es.legal_unit_id,
    es.enterprise_id,
    es.primary_for_enterprise,
    es.primary_for_legal_unit,
    COALESCE(es_stats.stats, '{}'::jsonb) AS stats,
    public.jsonb_stats_to_agg(COALESCE(es_stats.stats, '{}'::jsonb)) AS stats_summary,
    ARRAY[t.unit_id] AS related_establishment_ids,
    ARRAY[]::integer[] AS excluded_establishment_ids,
        CASE
            WHEN public.unit_counts_in(st.used_for_counting, es.valid_from, es.valid_until, es.birth_date, es.death_date, t.valid_from, t.valid_until) THEN ARRAY[t.unit_id]
            ELSE '{}'::integer[]
        END AS included_establishment_ids,
        CASE
            WHEN es.legal_unit_id IS NOT NULL THEN ARRAY[es.legal_unit_id]
            ELSE ARRAY[]::integer[]
        END AS related_legal_unit_ids,
    ARRAY[]::integer[] AS excluded_legal_unit_ids,
    ARRAY[]::integer[] AS included_legal_unit_ids,
        CASE
            WHEN es.enterprise_id IS NOT NULL THEN ARRAY[es.enterprise_id]
            ELSE ARRAY[]::integer[]
        END AS related_enterprise_ids,
    ARRAY[]::integer[] AS excluded_enterprise_ids,
    ARRAY[]::integer[] AS included_enterprise_ids
   FROM public.timesegments t
     JOIN LATERAL ( SELECT es_1.id,
            es_1.valid_range,
            es_1.valid_from,
            es_1.valid_to,
            es_1.valid_until,
            es_1.name,
            es_1.birth_date,
            es_1.death_date,
            es_1.free_econ_zone,
            es_1.sector_id,
            es_1.status_id,
            es_1.edit_comment,
            es_1.edit_by_user_id,
            es_1.edit_at,
            es_1.unit_size_id,
            es_1.data_source_id,
            es_1.enterprise_id,
            es_1.legal_unit_id,
            es_1.primary_for_legal_unit,
            es_1.primary_for_enterprise,
            es_1.image_id
           FROM public.establishment es_1
          WHERE es_1.id = t.unit_id AND public.from_until_overlaps(t.valid_from, t.valid_until, es_1.valid_from, es_1.valid_until)
          ORDER BY es_1.id DESC, es_1.valid_from DESC
         LIMIT 1) es ON true
     LEFT JOIN establishment_stats es_stats ON es_stats.unit_id = t.unit_id AND es_stats.valid_from = t.valid_from
     LEFT JOIN LATERAL ( SELECT a.id,
            a.valid_range,
            a.valid_from,
            a.valid_to,
            a.valid_until,
            a.type,
            a.category_id,
            a.data_source_id,
            a.edit_comment,
            a.edit_by_user_id,
            a.edit_at,
            a.establishment_id,
            a.legal_unit_id
           FROM public.activity a
          WHERE a.establishment_id = es.id AND a.type = 'primary'::public.activity_type AND public.from_until_overlaps(t.valid_from, t.valid_until, a.valid_from, a.valid_until)
          ORDER BY a.id DESC
         LIMIT 1) pa ON true
     LEFT JOIN public.activity_category pac ON pa.category_id = pac.id
     LEFT JOIN LATERAL ( SELECT a.id,
            a.valid_range,
            a.valid_from,
            a.valid_to,
            a.valid_until,
            a.type,
            a.category_id,
            a.data_source_id,
            a.edit_comment,
            a.edit_by_user_id,
            a.edit_at,
            a.establishment_id,
            a.legal_unit_id
           FROM public.activity a
          WHERE a.establishment_id = es.id AND a.type = 'secondary'::public.activity_type AND public.from_until_overlaps(t.valid_from, t.valid_until, a.valid_from, a.valid_until)
          ORDER BY a.id DESC
         LIMIT 1) sa ON true
     LEFT JOIN public.activity_category sac ON sa.category_id = sac.id
     LEFT JOIN public.sector s ON es.sector_id = s.id
     LEFT JOIN LATERAL ( SELECT l.id,
            l.valid_range,
            l.valid_from,
            l.valid_to,
            l.valid_until,
            l.type,
            l.address_part1,
            l.address_part2,
            l.address_part3,
            l.postcode,
            l.postplace,
            l.region_id,
            l.country_id,
            l.latitude,
            l.longitude,
            l.altitude,
            l.establishment_id,
            l.legal_unit_id,
            l.data_source_id,
            l.edit_comment,
            l.edit_by_user_id,
            l.edit_at
           FROM public.location l
          WHERE l.establishment_id = es.id AND l.type = 'physical'::public.location_type AND public.from_until_overlaps(t.valid_from, t.valid_until, l.valid_from, l.valid_until)
          ORDER BY l.id DESC
         LIMIT 1) phl ON true
     LEFT JOIN public.region phr ON phl.region_id = phr.id
     LEFT JOIN public.country phc ON phl.country_id = phc.id
     LEFT JOIN LATERAL ( SELECT l.id,
            l.valid_range,
            l.valid_from,
            l.valid_to,
            l.valid_until,
            l.type,
            l.address_part1,
            l.address_part2,
            l.address_part3,
            l.postcode,
            l.postplace,
            l.region_id,
            l.country_id,
            l.latitude,
            l.longitude,
            l.altitude,
            l.establishment_id,
            l.legal_unit_id,
            l.data_source_id,
            l.edit_comment,
            l.edit_by_user_id,
            l.edit_at
           FROM public.location l
          WHERE l.establishment_id = es.id AND l.type = 'postal'::public.location_type AND public.from_until_overlaps(t.valid_from, t.valid_until, l.valid_from, l.valid_until)
          ORDER BY l.id DESC
         LIMIT 1) pol ON true
     LEFT JOIN public.region por ON pol.region_id = por.id
     LEFT JOIN public.country poc ON pol.country_id = poc.id
     LEFT JOIN LATERAL ( SELECT c_1.id,
            c_1.valid_range,
            c_1.valid_from,
            c_1.valid_to,
            c_1.valid_until,
            c_1.web_address,
            c_1.email_address,
            c_1.phone_number,
            c_1.landline,
            c_1.mobile_number,
            c_1.fax_number,
            c_1.establishment_id,
            c_1.legal_unit_id,
            c_1.data_source_id,
            c_1.edit_comment,
            c_1.edit_by_user_id,
            c_1.edit_at
           FROM public.contact c_1
          WHERE c_1.establishment_id = es.id AND public.from_until_overlaps(t.valid_from, t.valid_until, c_1.valid_from, c_1.valid_until)
          ORDER BY c_1.id DESC
         LIMIT 1) c ON true
     LEFT JOIN public.unit_size us ON es.unit_size_id = us.id
     LEFT JOIN public.status st ON es.status_id = st.id
     LEFT JOIN LATERAL ( SELECT array_agg(DISTINCT sfu.data_source_id) FILTER (WHERE sfu.data_source_id IS NOT NULL) AS data_source_ids
           FROM public.stat_for_unit sfu
          WHERE sfu.establishment_id = es.id AND public.from_until_overlaps(t.valid_from, t.valid_until, sfu.valid_from, sfu.valid_until)) sfu_ds ON true
     LEFT JOIN LATERAL ( SELECT sfu.edit_comment,
            sfu.edit_by_user_id,
            sfu.edit_at
           FROM public.stat_for_unit sfu
          WHERE sfu.establishment_id = es.id AND public.from_until_overlaps(t.valid_from, t.valid_until, sfu.valid_from, sfu.valid_until)
          ORDER BY sfu.edit_at DESC
         LIMIT 1) sfu_le ON true
     LEFT JOIN LATERAL ( SELECT array_agg(ds_1.id) AS ids,
            array_agg(ds_1.code) AS codes
           FROM public.data_source ds_1
          WHERE COALESCE(ds_1.id = es.data_source_id, false) OR COALESCE(ds_1.id = pa.data_source_id, false) OR COALESCE(ds_1.id = sa.data_source_id, false) OR COALESCE(ds_1.id = phl.data_source_id, false) OR COALESCE(ds_1.id = pol.data_source_id, false) OR COALESCE(ds_1.id = c.data_source_id, false) OR COALESCE(ds_1.id = ANY (sfu_ds.data_source_ids), false)) ds ON true
     LEFT JOIN LATERAL ( SELECT all_edits.edit_comment,
            all_edits.edit_by_user_id,
            all_edits.edit_at
           FROM ( VALUES (es.edit_comment,es.edit_by_user_id,es.edit_at), (pa.edit_comment,pa.edit_by_user_id,pa.edit_at), (sa.edit_comment,sa.edit_by_user_id,sa.edit_at), (phl.edit_comment,phl.edit_by_user_id,phl.edit_at), (pol.edit_comment,pol.edit_by_user_id,pol.edit_at), (c.edit_comment,c.edit_by_user_id,c.edit_at), (sfu_le.edit_comment,sfu_le.edit_by_user_id,sfu_le.edit_at)) all_edits(edit_comment, edit_by_user_id, edit_at)
          WHERE all_edits.edit_at IS NOT NULL
          ORDER BY all_edits.edit_at DESC
         LIMIT 1) last_edit ON true,
    public.settings current_settings
  WHERE t.unit_type = 'establishment'::public.statistical_unit_type AND (p_unit_ids IS NULL OR t.unit_id = ANY (p_unit_ids))
  ORDER BY t.unit_type, t.unit_id, t.valid_from
$function$
;

CREATE OR REPLACE FUNCTION public.timeline_legal_unit_def_for(p_unit_ids integer[])
 RETURNS SETOF timeline_legal_unit
 LANGUAGE sql
 STABLE
AS $function$
 WITH legal_unit_stats AS (
         SELECT t.unit_id,
            t.valid_from,
            public.jsonb_stats_agg(sd.code::text, sfu.stat) FILTER (WHERE sd.code IS NOT NULL) AS stats
           FROM public.timesegments t
             JOIN public.stat_for_unit sfu ON sfu.legal_unit_id = t.unit_id AND public.from_until_overlaps(t.valid_from, t.valid_until, sfu.valid_from, sfu.valid_until)
             JOIN public.stat_definition sd ON sfu.stat_definition_id = sd.id
          WHERE t.unit_type = 'legal_unit'::public.statistical_unit_type AND (p_unit_ids IS NULL OR t.unit_id = ANY (p_unit_ids))
          GROUP BY t.unit_id, t.valid_from
        ), establishment_aggs AS (
         SELECT t.unit_id,
            t.valid_from,
            array_agg(DISTINCT tes.establishment_id) FILTER (WHERE tes.establishment_id IS NOT NULL) AS related_establishment_ids,
            array_agg(DISTINCT tes.establishment_id) FILTER (WHERE tes.establishment_id IS NOT NULL AND NOT tes.used_for_counting) AS excluded_establishment_ids,
            array_agg(DISTINCT tes.establishment_id) FILTER (WHERE tes.establishment_id IS NOT NULL AND tes.used_for_counting) AS included_establishment_ids,
            public.jsonb_stats_merge_agg(tes.stats_summary) FILTER (WHERE tes.used_for_counting) AS stats_summary
           FROM public.timesegments t
             JOIN public.timeline_establishment tes ON tes.legal_unit_id = t.unit_id AND public.from_until_overlaps(t.valid_from, t.valid_until, tes.valid_from, tes.valid_until)
          WHERE t.unit_type = 'legal_unit'::public.statistical_unit_type AND (p_unit_ids IS NULL OR t.unit_id = ANY (p_unit_ids))
          GROUP BY t.unit_id, t.valid_from
        ), basis AS (
         SELECT t.unit_type,
            t.unit_id,
            t.valid_from,
            (t.valid_until - '1 day'::interval)::date AS valid_to,
            t.valid_until,
            lu.name,
            lu.birth_date,
            lu.death_date,
            to_tsvector('simple'::regconfig, lu.name::text) AS search,
            pa.category_id AS primary_activity_category_id,
            pac.path AS primary_activity_category_path,
            pac.code AS primary_activity_category_code,
            sa.category_id AS secondary_activity_category_id,
            sac.path AS secondary_activity_category_path,
            sac.code AS secondary_activity_category_code,
            NULLIF(array_remove(ARRAY[pac.path, sac.path], NULL::public.ltree), '{}'::public.ltree[]) AS activity_category_paths,
            s.id AS sector_id,
            s.path AS sector_path,
            s.code AS sector_code,
            s.name AS sector_name,
            COALESCE(ds.ids, ARRAY[]::integer[]) AS data_source_ids,
            COALESCE(ds.codes, ARRAY[]::text[]) AS data_source_codes,
            lf.id AS legal_form_id,
            lf.code AS legal_form_code,
            lf.name AS legal_form_name,
            phl.address_part1 AS physical_address_part1,
            phl.address_part2 AS physical_address_part2,
            phl.address_part3 AS physical_address_part3,
            phl.postcode AS physical_postcode,
            phl.postplace AS physical_postplace,
            phl.region_id AS physical_region_id,
            phr.path AS physical_region_path,
            phr.code AS physical_region_code,
            phl.country_id AS physical_country_id,
            phc.iso_2 AS physical_country_iso_2,
            phl.latitude,
            phl.longitude,
            phl.altitude,
            current_settings.country_id = phl.country_id AS domestic,
            pol.address_part1 AS postal_address_part1,
            pol.address_part2 AS postal_address_part2,
            pol.address_part3 AS postal_address_part3,
            pol.postcode AS postal_postcode,
            pol.postplace AS postal_postplace,
            pol.region_id AS postal_region_id,
            por.path AS postal_region_path,
            por.code AS postal_region_code,
            pol.country_id AS postal_country_id,
            poc.iso_2 AS postal_country_iso_2,
            c.web_address,
            c.email_address,
            c.phone_number,
            c.landline,
            c.mobile_number,
            c.fax_number,
            lu.unit_size_id,
            us.code AS unit_size_code,
            lu.status_id,
            st.code AS status_code,
            public.unit_counts_in(st.used_for_counting, lu.valid_from, lu.valid_until, lu.birth_date, lu.death_date, t.valid_from, t.valid_until) AS used_for_counting,
            last_edit.edit_comment AS last_edit_comment,
            last_edit.edit_by_user_id AS last_edit_by_user_id,
            last_edit.edit_at AS last_edit_at,
            true AS has_legal_unit,
            lu.id AS legal_unit_id,
            lu.enterprise_id,
            lu.primary_for_enterprise,
            COALESCE(lu_stats.stats, '{}'::jsonb) AS stats,
            public.jsonb_stats_to_agg(COALESCE(lu_stats.stats, '{}'::jsonb)) AS stats_summary
           FROM public.timesegments t
             JOIN LATERAL ( SELECT lu_1.id,
                    lu_1.valid_range,
                    lu_1.valid_from,
                    lu_1.valid_to,
                    lu_1.valid_until,
                    lu_1.name,
                    lu_1.birth_date,
                    lu_1.death_date,
                    lu_1.free_econ_zone,
                    lu_1.sector_id,
                    lu_1.status_id,
                    lu_1.legal_form_id,
                    lu_1.edit_comment,
                    lu_1.edit_by_user_id,
                    lu_1.edit_at,
                    lu_1.unit_size_id,
                    lu_1.foreign_participation_id,
                    lu_1.data_source_id,
                    lu_1.enterprise_id,
                    lu_1.primary_for_enterprise,
                    lu_1.image_id
                   FROM public.legal_unit lu_1
                  WHERE lu_1.id = t.unit_id AND public.from_until_overlaps(t.valid_from, t.valid_until, lu_1.valid_from, lu_1.valid_until)
                  ORDER BY lu_1.id DESC, lu_1.valid_from DESC
                 LIMIT 1) lu ON true
             LEFT JOIN legal_unit_stats lu_stats ON lu_stats.unit_id = t.unit_id AND lu_stats.valid_from = t.valid_from
             LEFT JOIN LATERAL ( SELECT a.id,
                    a.valid_range,
                    a.valid_from,
                    a.valid_to,
                    a.valid_until,
                    a.type,
                    a.category_id,
                    a.data_source_id,
                    a.edit_comment,
                    a.edit_by_user_id,
                    a.edit_at,
                    a.establishment_id,
                    a.legal_unit_id
                   FROM public.activity a
                  WHERE a.legal_unit_id = lu.id AND a.type = 'primary'::public.activity_type AND public.from_until_overlaps(t.valid_from, t.valid_until, a.valid_from, a.valid_until)
                  ORDER BY a.id DESC
                 LIMIT 1) pa ON true
             LEFT JOIN public.activity_category pac ON pa.category_id = pac.id
             LEFT JOIN LATERAL ( SELECT a.id,
                    a.valid_range,
                    a.valid_from,
                    a.valid_to,
                    a.valid_until,
                    a.type,
                    a.category_id,
                    a.data_source_id,
                    a.edit_comment,
                    a.edit_by_user_id,
                    a.edit_at,
                    a.establishment_id,
                    a.legal_unit_id
                   FROM public.activity a
                  WHERE a.legal_unit_id = lu.id AND a.type = 'secondary'::public.activity_type AND public.from_until_overlaps(t.valid_from, t.valid_until, a.valid_from, a.valid_until)
                  ORDER BY a.id DESC
                 LIMIT 1) sa ON true
             LEFT JOIN public.activity_category sac ON sa.category_id = sac.id
             LEFT JOIN public.sector s ON lu.sector_id = s.id
             LEFT JOIN public.legal_form lf ON lu.legal_form_id = lf.id
             LEFT JOIN LATERAL ( SELECT l.id,
                    l.valid_range,
                    l.valid_from,
                    l.valid_to,
                    l.valid_until,
                    l.type,
                    l.address_part1,
                    l.address_part2,
                    l.address_part3,
                    l.postcode,
                    l.postplace,
                    l.region_id,
                    l.country_id,
                    l.latitude,
                    l.longitude,
                    l.altitude,
                    l.establishment_id,
                    l.legal_unit_id,
                    l.data_source_id,
                    l.edit_comment,
                    l.edit_by_user_id,
                    l.edit_at
                   FROM public.location l
                  WHERE l.legal_unit_id = lu.id AND l.type = 'physical'::public.location_type AND public.from_until_overlaps(t.valid_from, t.valid_until, l.valid_from, l.valid_until)
                  ORDER BY l.id DESC
                 LIMIT 1) phl ON true
             LEFT JOIN public.region phr ON phl.region_id = phr.id
             LEFT JOIN public.country phc ON phl.country_id = phc.id
             LEFT JOIN LATERAL ( SELECT l.id,
                    l.valid_range,
                    l.valid_from,
                    l.valid_to,
                    l.valid_until,
                    l.type,
                    l.address_part1,
                    l.address_part2,
                    l.address_part3,
                    l.postcode,
                    l.postplace,
                    l.region_id,
                    l.country_id,
                    l.latitude,
                    l.longitude,
                    l.altitude,
                    l.establishment_id,
                    l.legal_unit_id,
                    l.data_source_id,
                    l.edit_comment,
                    l.edit_by_user_id,
                    l.edit_at
                   FROM public.location l
                  WHERE l.legal_unit_id = lu.id AND l.type = 'postal'::public.location_type AND public.from_until_overlaps(t.valid_from, t.valid_until, l.valid_from, l.valid_until)
                  ORDER BY l.id DESC
                 LIMIT 1) pol ON true
             LEFT JOIN public.region por ON pol.region_id = por.id
             LEFT JOIN public.country poc ON pol.country_id = poc.id
             LEFT JOIN LATERAL ( SELECT c_1.id,
                    c_1.valid_range,
                    c_1.valid_from,
                    c_1.valid_to,
                    c_1.valid_until,
                    c_1.web_address,
                    c_1.email_address,
                    c_1.phone_number,
                    c_1.landline,
                    c_1.mobile_number,
                    c_1.fax_number,
                    c_1.establishment_id,
                    c_1.legal_unit_id,
                    c_1.data_source_id,
                    c_1.edit_comment,
                    c_1.edit_by_user_id,
                    c_1.edit_at
                   FROM public.contact c_1
                  WHERE c_1.legal_unit_id = lu.id AND public.from_until_overlaps(t.valid_from, t.valid_until, c_1.valid_from, c_1.valid_until)
                  ORDER BY c_1.id DESC
                 LIMIT 1) c ON true
             LEFT JOIN public.unit_size us ON lu.unit_size_id = us.id
             LEFT JOIN public.status st ON lu.status_id = st.id
             LEFT JOIN LATERAL ( SELECT array_agg(DISTINCT sfu.data_source_id) FILTER (WHERE sfu.data_source_id IS NOT NULL) AS data_source_ids
                   FROM public.stat_for_unit sfu
                  WHERE sfu.legal_unit_id = lu.id AND public.from_until_overlaps(t.valid_from, t.valid_until, sfu.valid_from, sfu.valid_until)) sfu_ds ON true
             LEFT JOIN LATERAL ( SELECT sfu.edit_comment,
                    sfu.edit_by_user_id,
                    sfu.edit_at
                   FROM public.stat_for_unit sfu
                  WHERE sfu.legal_unit_id = lu.id AND public.from_until_overlaps(t.valid_from, t.valid_until, sfu.valid_from, sfu.valid_until)
                  ORDER BY sfu.edit_at DESC
                 LIMIT 1) sfu_le ON true
             LEFT JOIN LATERAL ( SELECT array_agg(ds_1.id) AS ids,
                    array_agg(ds_1.code) AS codes
                   FROM public.data_source ds_1
                  WHERE COALESCE(ds_1.id = lu.data_source_id, false) OR COALESCE(ds_1.id = pa.data_source_id, false) OR COALESCE(ds_1.id = sa.data_source_id, false) OR COALESCE(ds_1.id = phl.data_source_id, false) OR COALESCE(ds_1.id = pol.data_source_id, false) OR COALESCE(ds_1.id = c.data_source_id, false) OR COALESCE(ds_1.id = ANY (sfu_ds.data_source_ids), false)) ds ON true
             LEFT JOIN LATERAL ( SELECT all_edits.edit_comment,
                    all_edits.edit_by_user_id,
                    all_edits.edit_at
                   FROM ( VALUES (lu.edit_comment,lu.edit_by_user_id,lu.edit_at), (pa.edit_comment,pa.edit_by_user_id,pa.edit_at), (sa.edit_comment,sa.edit_by_user_id,sa.edit_at), (phl.edit_comment,phl.edit_by_user_id,phl.edit_at), (pol.edit_comment,pol.edit_by_user_id,pol.edit_at), (c.edit_comment,c.edit_by_user_id,c.edit_at), (sfu_le.edit_comment,sfu_le.edit_by_user_id,sfu_le.edit_at)) all_edits(edit_comment, edit_by_user_id, edit_at)
                  WHERE all_edits.edit_at IS NOT NULL
                  ORDER BY all_edits.edit_at DESC
                 LIMIT 1) last_edit ON true,
            public.settings current_settings
          WHERE t.unit_type = 'legal_unit'::public.statistical_unit_type AND (p_unit_ids IS NULL OR t.unit_id = ANY (p_unit_ids))
        )
 SELECT basis.unit_type,
    basis.unit_id,
    basis.valid_from,
    basis.valid_to,
    basis.valid_until,
    basis.name,
    basis.birth_date,
    basis.death_date,
    basis.search,
    basis.primary_activity_category_id,
    basis.primary_activity_category_path,
    basis.primary_activity_category_code,
    basis.secondary_activity_category_id,
    basis.secondary_activity_category_path,
    basis.secondary_activity_category_code,
    basis.activity_category_paths,
    basis.sector_id,
    basis.sector_path,
    basis.sector_code,
    basis.sector_name,
    ds_all.ids AS data_source_ids,
    public.data_source_codes(ds_all.ids) AS data_source_codes,
    basis.legal_form_id,
    basis.legal_form_code,
    basis.legal_form_name,
    basis.physical_address_part1,
    basis.physical_address_part2,
    basis.physical_address_part3,
    basis.physical_postcode,
    basis.physical_postplace,
    basis.physical_region_id,
    basis.physical_region_path,
    basis.physical_region_code,
    basis.physical_country_id,
    basis.physical_country_iso_2,
    basis.latitude,
    basis.longitude,
    basis.altitude,
    basis.domestic,
    basis.postal_address_part1,
    basis.postal_address_part2,
    basis.postal_address_part3,
    basis.postal_postcode,
    basis.postal_postplace,
    basis.postal_region_id,
    basis.postal_region_path,
    basis.postal_region_code,
    basis.postal_country_id,
    basis.postal_country_iso_2,
    basis.web_address,
    basis.email_address,
    basis.phone_number,
    basis.landline,
    basis.mobile_number,
    basis.fax_number,
    basis.unit_size_id,
    basis.unit_size_code,
    basis.status_id,
    basis.status_code,
    basis.used_for_counting,
    basis.last_edit_comment,
    basis.last_edit_by_user_id,
    basis.last_edit_at,
    basis.has_legal_unit,
    COALESCE(esa.related_establishment_ids, ARRAY[]::integer[]) AS related_establishment_ids,
    COALESCE(esa.excluded_establishment_ids, ARRAY[]::integer[]) AS excluded_establishment_ids,
    COALESCE(esa.included_establishment_ids, ARRAY[]::integer[]) AS included_establishment_ids,
    ARRAY[basis.unit_id] AS related_legal_unit_ids,
    ARRAY[]::integer[] AS excluded_legal_unit_ids,
        CASE
            WHEN basis.used_for_counting THEN ARRAY[basis.unit_id]
            ELSE '{}'::integer[]
        END AS included_legal_unit_ids,
        CASE
            WHEN basis.enterprise_id IS NOT NULL THEN ARRAY[basis.enterprise_id]
            ELSE ARRAY[]::integer[]
        END AS related_enterprise_ids,
    ARRAY[]::integer[] AS excluded_enterprise_ids,
    ARRAY[]::integer[] AS included_enterprise_ids,
    basis.legal_unit_id,
    basis.enterprise_id,
    basis.primary_for_enterprise,
    basis.stats,
        CASE
            WHEN basis.used_for_counting THEN COALESCE(public.jsonb_stats_lu_es_rollup(own => basis.stats_summary, parts => esa.stats_summary), '{}'::jsonb)
            ELSE '{}'::jsonb
        END AS stats_summary
   FROM basis
     LEFT JOIN establishment_aggs esa ON esa.unit_id = basis.unit_id AND esa.valid_from = basis.valid_from
     -- Its own values' sources, and those of the establishment statistics its stats_summary rolls up (wv4pmt).
     LEFT JOIN LATERAL ( SELECT array_agg(DISTINCT ids.id ORDER BY ids.id) AS ids
           FROM ( SELECT unnest(basis.data_source_ids) AS id
                UNION ALL
                 SELECT unnest(public.stat_data_source_ids(legal_unit_ids => NULL::integer[], establishment_ids => esa.included_establishment_ids, valid_from => basis.valid_from, valid_until => basis.valid_until)) AS id
                  WHERE basis.used_for_counting) ids) ds_all ON true
  ORDER BY basis.unit_type, basis.unit_id, basis.valid_from
$function$
;

CREATE OR REPLACE VIEW public.timeline_enterprise_def
 WITH (security_invoker='on') AS
 WITH aggregation AS (
         SELECT ten.enterprise_id,
            ten.valid_from,
            ten.valid_until,
            array_distinct_concat(sds.ids) AS data_source_ids,
            array_distinct_concat(COALESCE(array_cat(tlu.related_establishment_ids, tes.related_establishment_ids), tlu.related_establishment_ids, tes.related_establishment_ids)) AS related_establishment_ids,
            array_distinct_concat(COALESCE(array_cat(tlu.excluded_establishment_ids, tes.excluded_establishment_ids), tlu.excluded_establishment_ids, tes.excluded_establishment_ids)) AS excluded_establishment_ids,
            array_distinct_concat(COALESCE(array_cat(tlu.included_establishment_ids, tes.included_establishment_ids), tlu.included_establishment_ids, tes.included_establishment_ids)) AS included_establishment_ids,
            array_distinct_concat(tlu.related_legal_unit_ids) AS related_legal_unit_ids,
            array_distinct_concat(tlu.excluded_legal_unit_ids) AS excluded_legal_unit_ids,
            array_distinct_concat(tlu.included_legal_unit_ids) AS included_legal_unit_ids,
            COALESCE(jsonb_stats_merge_agg(COALESCE(jsonb_stats_merge(tlu.stats_summary, tes.stats_summary), tlu.stats_summary, tes.stats_summary)), '{}'::jsonb) AS stats_summary
           FROM ( SELECT t.unit_type,
                    t.unit_id,
                    t.valid_from,
                    t.valid_until,
                    en.id,
                    en.enabled,
                    en.short_name,
                    en.edit_comment,
                    en.edit_by_user_id,
                    en.edit_at,
                    en.id AS enterprise_id
                   FROM timesegments t
                     JOIN enterprise en ON t.unit_type = 'enterprise'::statistical_unit_type AND t.unit_id = en.id) ten
             LEFT JOIN LATERAL ( SELECT timeline_legal_unit.enterprise_id,
                    ten.valid_from,
                    ten.valid_until,
                    array_distinct_concat(timeline_legal_unit.related_establishment_ids) AS related_establishment_ids,
                    array_distinct_concat(timeline_legal_unit.excluded_establishment_ids) AS excluded_establishment_ids,
                    array_distinct_concat(timeline_legal_unit.included_establishment_ids) AS included_establishment_ids,
                    array_distinct_concat(timeline_legal_unit.included_establishment_ids) FILTER (WHERE timeline_legal_unit.used_for_counting) AS counted_establishment_ids,
                    array_agg(DISTINCT timeline_legal_unit.legal_unit_id) AS related_legal_unit_ids,
                    array_agg(DISTINCT timeline_legal_unit.legal_unit_id) FILTER (WHERE NOT timeline_legal_unit.used_for_counting) AS excluded_legal_unit_ids,
                    array_agg(DISTINCT timeline_legal_unit.legal_unit_id) FILTER (WHERE timeline_legal_unit.used_for_counting) AS included_legal_unit_ids,
                    jsonb_stats_merge_agg(timeline_legal_unit.stats_summary) FILTER (WHERE timeline_legal_unit.used_for_counting) AS stats_summary
                   FROM timeline_legal_unit
                  WHERE timeline_legal_unit.enterprise_id = ten.enterprise_id AND from_until_overlaps(ten.valid_from, ten.valid_until, timeline_legal_unit.valid_from, timeline_legal_unit.valid_until)
                  GROUP BY timeline_legal_unit.enterprise_id, ten.valid_from, ten.valid_until) tlu ON true
             LEFT JOIN LATERAL ( SELECT timeline_establishment.enterprise_id,
                    ten.valid_from,
                    ten.valid_until,
                    array_agg(DISTINCT timeline_establishment.establishment_id) AS related_establishment_ids,
                    array_agg(DISTINCT timeline_establishment.establishment_id) FILTER (WHERE NOT timeline_establishment.used_for_counting) AS excluded_establishment_ids,
                    array_agg(DISTINCT timeline_establishment.establishment_id) FILTER (WHERE timeline_establishment.used_for_counting) AS included_establishment_ids,
                    jsonb_stats_merge_agg(timeline_establishment.stats_summary) FILTER (WHERE timeline_establishment.used_for_counting) AS stats_summary
                   FROM timeline_establishment
                  WHERE timeline_establishment.enterprise_id = ten.enterprise_id AND from_until_overlaps(ten.valid_from, ten.valid_until, timeline_establishment.valid_from, timeline_establishment.valid_until)
                  GROUP BY timeline_establishment.enterprise_id, ten.valid_from, ten.valid_until) tes ON true
             -- The sources of the statistic values its stats_summary rolls up: counted legal units', their counted
             -- establishments' and its counted establishments without a legal unit (wv4pmt).
             LEFT JOIN LATERAL ( SELECT public.stat_data_source_ids(legal_unit_ids => tlu.included_legal_unit_ids, establishment_ids => array_cat(tlu.counted_establishment_ids, tes.included_establishment_ids), valid_from => ten.valid_from, valid_until => ten.valid_until) AS ids) sds ON true
          GROUP BY ten.enterprise_id, ten.valid_from, ten.valid_until
        ), enterprise_with_primary_and_aggregation AS (
         SELECT ds_all.ids AS data_source_ids,
            public.data_source_codes(ds_all.ids) AS data_source_codes,
            basis.unit_type,
            basis.unit_id,
            basis.valid_from,
            basis.valid_until,
            basis.enterprise_id,
            basis.name,
            basis.birth_date,
            basis.death_date,
            basis.primary_activity_category_id,
            basis.primary_activity_category_path,
            basis.primary_activity_category_code,
            basis.secondary_activity_category_id,
            basis.secondary_activity_category_path,
            basis.secondary_activity_category_code,
            basis.sector_id,
            basis.sector_path,
            basis.sector_code,
            basis.sector_name,
            basis.legal_form_id,
            basis.legal_form_code,
            basis.legal_form_name,
            basis.physical_address_part1,
            basis.physical_address_part2,
            basis.physical_address_part3,
            basis.physical_postcode,
            basis.physical_postplace,
            basis.physical_region_id,
            basis.physical_region_path,
            basis.physical_region_code,
            basis.physical_country_id,
            basis.physical_country_iso_2,
            basis.latitude,
            basis.longitude,
            basis.altitude,
            basis.domestic,
            basis.postal_address_part1,
            basis.postal_address_part2,
            basis.postal_address_part3,
            basis.postal_postcode,
            basis.postal_postplace,
            basis.postal_region_id,
            basis.postal_region_path,
            basis.postal_region_code,
            basis.postal_country_id,
            basis.postal_country_iso_2,
            basis.web_address,
            basis.email_address,
            basis.phone_number,
            basis.landline,
            basis.mobile_number,
            basis.fax_number,
            basis.unit_size_id,
            basis.unit_size_code,
            basis.status_id,
            basis.status_code,
            basis.used_for_counting,
            basis.last_edit_comment,
            basis.last_edit_by_user_id,
            basis.last_edit_at,
            basis.has_legal_unit,
            basis.primary_legal_unit_id,
            basis.primary_establishment_id,
            aggregation.related_establishment_ids,
            aggregation.excluded_establishment_ids,
            aggregation.included_establishment_ids,
            aggregation.related_legal_unit_ids,
            aggregation.excluded_legal_unit_ids,
            aggregation.included_legal_unit_ids,
            aggregation.stats_summary
           FROM ( SELECT ten.unit_type,
                    ten.unit_id,
                    ten.valid_from,
                    ten.valid_until,
                    ten.enterprise_id,
                    COALESCE(NULLIF(ten.short_name::text, ''::text), enplu.name::text, enpes.name::text) AS name,
                    COALESCE(enplu.birth_date, enpes.birth_date) AS birth_date,
                    COALESCE(enplu.death_date, enpes.death_date) AS death_date,
                    COALESCE(enplu.primary_activity_category_id, enpes.primary_activity_category_id) AS primary_activity_category_id,
                    COALESCE(enplu.primary_activity_category_path, enpes.primary_activity_category_path) AS primary_activity_category_path,
                    COALESCE(enplu.primary_activity_category_code, enpes.primary_activity_category_code) AS primary_activity_category_code,
                    COALESCE(enplu.secondary_activity_category_id, enpes.secondary_activity_category_id) AS secondary_activity_category_id,
                    COALESCE(enplu.secondary_activity_category_path, enpes.secondary_activity_category_path) AS secondary_activity_category_path,
                    COALESCE(enplu.secondary_activity_category_code, enpes.secondary_activity_category_code) AS secondary_activity_category_code,
                    COALESCE(enplu.sector_id, enpes.sector_id) AS sector_id,
                    COALESCE(enplu.sector_path, enpes.sector_path) AS sector_path,
                    COALESCE(enplu.sector_code, enpes.sector_code) AS sector_code,
                    COALESCE(enplu.sector_name, enpes.sector_name) AS sector_name,
                    ( SELECT array_agg(DISTINCT ids.id) AS array_agg
                           FROM ( SELECT unnest(enplu.data_source_ids) AS id
                                UNION
                                 SELECT unnest(enpes.data_source_ids) AS id) ids) AS data_source_ids,
                    ( SELECT array_agg(DISTINCT codes.code) AS array_agg
                           FROM ( SELECT unnest(enplu.data_source_codes) AS code
                                UNION
                                 SELECT unnest(enpes.data_source_codes) AS code) codes) AS data_source_codes,
                    enplu.legal_form_id,
                    enplu.legal_form_code,
                    enplu.legal_form_name,
                    COALESCE(enplu.physical_address_part1, enpes.physical_address_part1) AS physical_address_part1,
                    COALESCE(enplu.physical_address_part2, enpes.physical_address_part2) AS physical_address_part2,
                    COALESCE(enplu.physical_address_part3, enpes.physical_address_part3) AS physical_address_part3,
                    COALESCE(enplu.physical_postcode, enpes.physical_postcode) AS physical_postcode,
                    COALESCE(enplu.physical_postplace, enpes.physical_postplace) AS physical_postplace,
                    COALESCE(enplu.physical_region_id, enpes.physical_region_id) AS physical_region_id,
                    COALESCE(enplu.physical_region_path, enpes.physical_region_path) AS physical_region_path,
                    COALESCE(enplu.physical_region_code, enpes.physical_region_code) AS physical_region_code,
                    COALESCE(enplu.physical_country_id, enpes.physical_country_id) AS physical_country_id,
                    COALESCE(enplu.physical_country_iso_2, enpes.physical_country_iso_2) AS physical_country_iso_2,
                    COALESCE(enplu.latitude, enpes.latitude) AS latitude,
                    COALESCE(enplu.longitude, enpes.longitude) AS longitude,
                    COALESCE(enplu.altitude, enpes.altitude) AS altitude,
                    COALESCE(enplu.domestic, enpes.domestic) AS domestic,
                    COALESCE(enplu.postal_address_part1, enpes.postal_address_part1) AS postal_address_part1,
                    COALESCE(enplu.postal_address_part2, enpes.postal_address_part2) AS postal_address_part2,
                    COALESCE(enplu.postal_address_part3, enpes.postal_address_part3) AS postal_address_part3,
                    COALESCE(enplu.postal_postcode, enpes.postal_postcode) AS postal_postcode,
                    COALESCE(enplu.postal_postplace, enpes.postal_postplace) AS postal_postplace,
                    COALESCE(enplu.postal_region_id, enpes.postal_region_id) AS postal_region_id,
                    COALESCE(enplu.postal_region_path, enpes.postal_region_path) AS postal_region_path,
                    COALESCE(enplu.postal_region_code, enpes.postal_region_code) AS postal_region_code,
                    COALESCE(enplu.postal_country_id, enpes.postal_country_id) AS postal_country_id,
                    COALESCE(enplu.postal_country_iso_2, enpes.postal_country_iso_2) AS postal_country_iso_2,
                    COALESCE(enplu.web_address, enpes.web_address) AS web_address,
                    COALESCE(enplu.email_address, enpes.email_address) AS email_address,
                    COALESCE(enplu.phone_number, enpes.phone_number) AS phone_number,
                    COALESCE(enplu.landline, enpes.landline) AS landline,
                    COALESCE(enplu.mobile_number, enpes.mobile_number) AS mobile_number,
                    COALESCE(enplu.fax_number, enpes.fax_number) AS fax_number,
                    COALESCE(enplu.unit_size_id, enpes.unit_size_id) AS unit_size_id,
                    COALESCE(enplu.unit_size_code, enpes.unit_size_code) AS unit_size_code,
                    COALESCE(enplu.status_id, enpes.status_id) AS status_id,
                    COALESCE(enplu.status_code, enpes.status_code) AS status_code,
                    COALESCE(enplu.used_for_counting, enpes.used_for_counting) AS used_for_counting,
                    last_edit.edit_comment AS last_edit_comment,
                    last_edit.edit_by_user_id AS last_edit_by_user_id,
                    last_edit.edit_at AS last_edit_at,
                    GREATEST(enplu.has_legal_unit, enpes.has_legal_unit) AS has_legal_unit,
                    enplu.legal_unit_id AS primary_legal_unit_id,
                    enpes.establishment_id AS primary_establishment_id
                   FROM ( SELECT t.unit_type,
                            t.unit_id,
                            t.valid_from,
                            t.valid_until,
                            en.id,
                            en.enabled,
                            en.short_name,
                            en.edit_comment,
                            en.edit_by_user_id,
                            en.edit_at,
                            en.id AS enterprise_id
                           FROM timesegments t
                             JOIN enterprise en ON t.unit_type = 'enterprise'::statistical_unit_type AND t.unit_id = en.id) ten
                     LEFT JOIN LATERAL ( SELECT enplu_1.unit_type,
                            enplu_1.unit_id,
                            enplu_1.valid_from,
                            enplu_1.valid_to,
                            enplu_1.valid_until,
                            enplu_1.name,
                            enplu_1.birth_date,
                            enplu_1.death_date,
                            enplu_1.search,
                            enplu_1.primary_activity_category_id,
                            enplu_1.primary_activity_category_path,
                            enplu_1.primary_activity_category_code,
                            enplu_1.secondary_activity_category_id,
                            enplu_1.secondary_activity_category_path,
                            enplu_1.secondary_activity_category_code,
                            enplu_1.activity_category_paths,
                            enplu_1.sector_id,
                            enplu_1.sector_path,
                            enplu_1.sector_code,
                            enplu_1.sector_name,
                            enplu_1.data_source_ids,
                            enplu_1.data_source_codes,
                            enplu_1.legal_form_id,
                            enplu_1.legal_form_code,
                            enplu_1.legal_form_name,
                            enplu_1.physical_address_part1,
                            enplu_1.physical_address_part2,
                            enplu_1.physical_address_part3,
                            enplu_1.physical_postcode,
                            enplu_1.physical_postplace,
                            enplu_1.physical_region_id,
                            enplu_1.physical_region_path,
                            enplu_1.physical_region_code,
                            enplu_1.physical_country_id,
                            enplu_1.physical_country_iso_2,
                            enplu_1.latitude,
                            enplu_1.longitude,
                            enplu_1.altitude,
                            enplu_1.domestic,
                            enplu_1.postal_address_part1,
                            enplu_1.postal_address_part2,
                            enplu_1.postal_address_part3,
                            enplu_1.postal_postcode,
                            enplu_1.postal_postplace,
                            enplu_1.postal_region_id,
                            enplu_1.postal_region_path,
                            enplu_1.postal_region_code,
                            enplu_1.postal_country_id,
                            enplu_1.postal_country_iso_2,
                            enplu_1.web_address,
                            enplu_1.email_address,
                            enplu_1.phone_number,
                            enplu_1.landline,
                            enplu_1.mobile_number,
                            enplu_1.fax_number,
                            enplu_1.unit_size_id,
                            enplu_1.unit_size_code,
                            enplu_1.status_id,
                            enplu_1.status_code,
                            enplu_1.used_for_counting,
                            enplu_1.last_edit_comment,
                            enplu_1.last_edit_by_user_id,
                            enplu_1.last_edit_at,
                            enplu_1.has_legal_unit,
                            enplu_1.related_establishment_ids,
                            enplu_1.excluded_establishment_ids,
                            enplu_1.included_establishment_ids,
                            enplu_1.related_legal_unit_ids,
                            enplu_1.excluded_legal_unit_ids,
                            enplu_1.included_legal_unit_ids,
                            enplu_1.related_enterprise_ids,
                            enplu_1.excluded_enterprise_ids,
                            enplu_1.included_enterprise_ids,
                            enplu_1.legal_unit_id,
                            enplu_1.enterprise_id,
                            enplu_1.primary_for_enterprise,
                            enplu_1.stats,
                            enplu_1.stats_summary
                           FROM timeline_legal_unit enplu_1
                          WHERE enplu_1.enterprise_id = ten.enterprise_id AND enplu_1.primary_for_enterprise = true AND from_until_overlaps(ten.valid_from, ten.valid_until, enplu_1.valid_from, enplu_1.valid_until)
                          ORDER BY enplu_1.valid_from DESC, enplu_1.legal_unit_id DESC
                         LIMIT 1) enplu ON true
                     LEFT JOIN LATERAL ( SELECT enpes_1.unit_type,
                            enpes_1.unit_id,
                            enpes_1.valid_from,
                            enpes_1.valid_to,
                            enpes_1.valid_until,
                            enpes_1.name,
                            enpes_1.birth_date,
                            enpes_1.death_date,
                            enpes_1.search,
                            enpes_1.primary_activity_category_id,
                            enpes_1.primary_activity_category_path,
                            enpes_1.primary_activity_category_code,
                            enpes_1.secondary_activity_category_id,
                            enpes_1.secondary_activity_category_path,
                            enpes_1.secondary_activity_category_code,
                            enpes_1.activity_category_paths,
                            enpes_1.sector_id,
                            enpes_1.sector_path,
                            enpes_1.sector_code,
                            enpes_1.sector_name,
                            enpes_1.data_source_ids,
                            enpes_1.data_source_codes,
                            enpes_1.legal_form_id,
                            enpes_1.legal_form_code,
                            enpes_1.legal_form_name,
                            enpes_1.physical_address_part1,
                            enpes_1.physical_address_part2,
                            enpes_1.physical_address_part3,
                            enpes_1.physical_postcode,
                            enpes_1.physical_postplace,
                            enpes_1.physical_region_id,
                            enpes_1.physical_region_path,
                            enpes_1.physical_region_code,
                            enpes_1.physical_country_id,
                            enpes_1.physical_country_iso_2,
                            enpes_1.latitude,
                            enpes_1.longitude,
                            enpes_1.altitude,
                            enpes_1.domestic,
                            enpes_1.postal_address_part1,
                            enpes_1.postal_address_part2,
                            enpes_1.postal_address_part3,
                            enpes_1.postal_postcode,
                            enpes_1.postal_postplace,
                            enpes_1.postal_region_id,
                            enpes_1.postal_region_path,
                            enpes_1.postal_region_code,
                            enpes_1.postal_country_id,
                            enpes_1.postal_country_iso_2,
                            enpes_1.web_address,
                            enpes_1.email_address,
                            enpes_1.phone_number,
                            enpes_1.landline,
                            enpes_1.mobile_number,
                            enpes_1.fax_number,
                            enpes_1.unit_size_id,
                            enpes_1.unit_size_code,
                            enpes_1.status_id,
                            enpes_1.status_code,
                            enpes_1.used_for_counting,
                            enpes_1.last_edit_comment,
                            enpes_1.last_edit_by_user_id,
                            enpes_1.last_edit_at,
                            enpes_1.has_legal_unit,
                            enpes_1.establishment_id,
                            enpes_1.legal_unit_id,
                            enpes_1.enterprise_id,
                            enpes_1.primary_for_enterprise,
                            enpes_1.primary_for_legal_unit,
                            enpes_1.stats,
                            enpes_1.stats_summary,
                            enpes_1.related_establishment_ids,
                            enpes_1.excluded_establishment_ids,
                            enpes_1.included_establishment_ids,
                            enpes_1.related_legal_unit_ids,
                            enpes_1.excluded_legal_unit_ids,
                            enpes_1.included_legal_unit_ids,
                            enpes_1.related_enterprise_ids,
                            enpes_1.excluded_enterprise_ids,
                            enpes_1.included_enterprise_ids
                           FROM timeline_establishment enpes_1
                          WHERE enpes_1.enterprise_id = ten.enterprise_id AND enpes_1.primary_for_enterprise = true AND from_until_overlaps(ten.valid_from, ten.valid_until, enpes_1.valid_from, enpes_1.valid_until)
                          ORDER BY enpes_1.valid_from DESC, enpes_1.establishment_id DESC
                         LIMIT 1) enpes ON true
                     LEFT JOIN LATERAL ( SELECT all_edits.edit_comment,
                            all_edits.edit_by_user_id,
                            all_edits.edit_at
                           FROM ( VALUES (ten.edit_comment,ten.edit_by_user_id,ten.edit_at), (enplu.last_edit_comment,enplu.last_edit_by_user_id,enplu.last_edit_at), (enpes.last_edit_comment,enpes.last_edit_by_user_id,enpes.last_edit_at)) all_edits(edit_comment, edit_by_user_id, edit_at)
                          WHERE all_edits.edit_at IS NOT NULL
                          ORDER BY all_edits.edit_at DESC
                         LIMIT 1) last_edit ON true) basis
             LEFT JOIN aggregation ON basis.enterprise_id = aggregation.enterprise_id AND basis.valid_from = aggregation.valid_from AND basis.valid_until = aggregation.valid_until
             -- What it shows from its primary legal unit (or primary establishment without one), and its rolled-up statistics (wv4pmt).
             LEFT JOIN LATERAL ( SELECT array_agg(DISTINCT ids.id ORDER BY ids.id) AS ids
                   FROM ( SELECT unnest(public.unit_value_data_source_ids(legal_unit_id => basis.primary_legal_unit_id, establishment_id => CASE WHEN basis.primary_legal_unit_id IS NULL THEN basis.primary_establishment_id END, valid_from => basis.valid_from, valid_until => basis.valid_until)) AS id
                        UNION ALL
                         SELECT unnest(aggregation.data_source_ids) AS id) ids) ds_all ON true
        )
 SELECT unit_type,
    unit_id,
    valid_from,
    (valid_until - '1 day'::interval)::date AS valid_to,
    valid_until,
    name,
    birth_date,
    death_date,
    to_tsvector('simple'::regconfig, name) AS search,
    primary_activity_category_id,
    primary_activity_category_path,
    primary_activity_category_code,
    secondary_activity_category_id,
    secondary_activity_category_path,
    secondary_activity_category_code,
    NULLIF(array_remove(ARRAY[primary_activity_category_path, secondary_activity_category_path], NULL::ltree), '{}'::ltree[]) AS activity_category_paths,
    sector_id,
    sector_path,
    sector_code,
    sector_name,
    data_source_ids,
    data_source_codes,
    legal_form_id,
    legal_form_code,
    legal_form_name,
    physical_address_part1,
    physical_address_part2,
    physical_address_part3,
    physical_postcode,
    physical_postplace,
    physical_region_id,
    physical_region_path,
    physical_region_code,
    physical_country_id,
    physical_country_iso_2,
    latitude,
    longitude,
    altitude,
    domestic,
    postal_address_part1,
    postal_address_part2,
    postal_address_part3,
    postal_postcode,
    postal_postplace,
    postal_region_id,
    postal_region_path,
    postal_region_code,
    postal_country_id,
    postal_country_iso_2,
    web_address,
    email_address,
    phone_number,
    landline,
    mobile_number,
    fax_number,
    unit_size_id,
    unit_size_code,
    status_id,
    status_code,
    used_for_counting,
    last_edit_comment,
    last_edit_by_user_id,
    last_edit_at,
    has_legal_unit,
    related_establishment_ids,
    excluded_establishment_ids,
    included_establishment_ids,
    related_legal_unit_ids,
    excluded_legal_unit_ids,
    included_legal_unit_ids,
    ARRAY[unit_id] AS related_enterprise_ids,
    ARRAY[]::integer[] AS excluded_enterprise_ids,
        CASE
            WHEN used_for_counting THEN ARRAY[unit_id]
            ELSE '{}'::integer[]
        END AS included_enterprise_ids,
    enterprise_id,
    primary_establishment_id,
    primary_legal_unit_id,
    stats_summary
   FROM enterprise_with_primary_and_aggregation
  ORDER BY unit_type, unit_id, valid_from
;

CREATE OR REPLACE PROCEDURE public.timeline_enterprise_refresh(IN p_unit_id_ranges int4multirange DEFAULT NULL::int4multirange)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    p_target_table text := 'timeline_enterprise';
    p_unit_type public.statistical_unit_type := 'enterprise';
    v_batch_size INT := 32768;
    v_def_view_name text := p_target_table || '_def';
    v_min_id int; v_max_id int; v_start_id int; v_end_id int;
    v_batch_num INT := 0;
    v_total_units INT;
    v_batch_start_time timestamptz;
    v_batch_duration_ms numeric;
    v_batch_speed numeric;
    v_current_batch_size int;
    v_unit_ids INT[];
BEGIN
    IF p_unit_id_ranges IS NULL THEN
        -- Full refresh: ANALYZE and use the generic view-based approach
        ANALYZE public.timesegments, public.enterprise, public.timeline_legal_unit, public.timeline_establishment;

        SELECT MIN(unit_id), MAX(unit_id), COUNT(unit_id) INTO v_min_id, v_max_id, v_total_units
        FROM public.timesegments WHERE unit_type = p_unit_type;
        IF v_min_id IS NULL THEN RETURN; END IF;

        RAISE DEBUG 'Refreshing enterprise timeline for % units in batches of %...', v_total_units, v_batch_size;
        FOR i IN v_min_id..v_max_id BY v_batch_size LOOP
            v_batch_start_time := clock_timestamp();
            v_batch_num := v_batch_num + 1;
            v_start_id := i; v_end_id := i + v_batch_size - 1;
            EXECUTE format('DELETE FROM public.%I WHERE unit_type = %L AND unit_id BETWEEN %L AND %L',
                           p_target_table, p_unit_type, v_start_id, v_end_id);
            EXECUTE format('INSERT INTO public.%I SELECT * FROM public.%I WHERE unit_type = %L AND unit_id BETWEEN %L AND %L',
                           p_target_table, v_def_view_name, p_unit_type, v_start_id, v_end_id);

            v_batch_duration_ms := (EXTRACT(EPOCH FROM (clock_timestamp() - v_batch_start_time))) * 1000;
            v_current_batch_size := v_batch_size;
            v_batch_speed := v_current_batch_size / (v_batch_duration_ms / 1000.0);
            RAISE DEBUG 'Enterprise timeline batch %/% done. (% units, % ms, % units/s)',
                v_batch_num, ceil(v_total_units::decimal / v_batch_size), v_current_batch_size,
                round(v_batch_duration_ms), round(v_batch_speed);
        END LOOP;

        EXECUTE format('ANALYZE public.%I', p_target_table);
    ELSE
        -- Partial refresh: Pre-materialize filtered tables to avoid O(n²) scan
        v_unit_ids := public.int4multirange_to_array(p_unit_id_ranges);

        -- Drop staging tables if exist from previous run (silent, no NOTICE)
        PERFORM set_config('client_min_messages', 'warning', true);
        DROP TABLE IF EXISTS public.timeline_legal_unit_filtered;
        DROP TABLE IF EXISTS public.timeline_establishment_filtered;
        DROP TABLE IF EXISTS pg_temp.timesegments_filtered;
        DROP TABLE IF EXISTS pg_temp.enterprise_filtered;
        PERFORM set_config('client_min_messages', 'notice', true);

        -- The batch's enterprises, materialized and analyzed for the same reason as their segments below:
        -- statistics on public.enterprise that undercount it (an ANALYZE after a rolled-back load leaves
        -- reltuples 0 over full pages) planned it as one row on the inner side of a nested loop, re-reading
        -- every enterprise per enterprise (3,000 enterprises 312 s against 2 s; ydmy4f).
        CREATE TEMP TABLE enterprise_filtered ON COMMIT DROP AS
        SELECT en.* FROM public.enterprise AS en WHERE en.id = ANY(v_unit_ids);
        CREATE UNIQUE INDEX ON pg_temp.enterprise_filtered (id);
        ANALYZE pg_temp.enterprise_filtered;

        -- The batch's enterprise segments, materialized and analyzed like the filtered timelines below: both
        -- joins read them once per enterprise, and statistics that undercount timesegments (a cloned database,
        -- an earlier rolled-back load) planned a scan of every enterprise segment per enterprise instead, growing
        -- with the square of the batch (3,000 enterprises 22 s, 500 enterprises 0.27 s; STATBUS-614).
        CREATE TEMP TABLE timesegments_filtered ON COMMIT DROP AS
        SELECT t.unit_type, t.unit_id, t.valid_from, t.valid_until
        FROM public.timesegments AS t
        WHERE t.unit_type = 'enterprise'::public.statistical_unit_type
          AND t.unit_id = ANY(v_unit_ids);
        CREATE INDEX ON pg_temp.timesegments_filtered (unit_id, valid_from);
        ANALYZE pg_temp.timesegments_filtered;

        -- Pre-filter timeline_legal_unit to only rows for these enterprises
        -- Use UNLOGGED for cross-session visibility (enables concurrency > 1)
        CREATE UNLOGGED TABLE public.timeline_legal_unit_filtered AS
        SELECT tlu.*
        FROM public.timeline_legal_unit tlu
        WHERE tlu.enterprise_id = ANY(v_unit_ids);

        -- Create index for the join
        CREATE INDEX ON public.timeline_legal_unit_filtered (enterprise_id, valid_from, valid_until);
        ANALYZE public.timeline_legal_unit_filtered;

        -- Pre-filter timeline_establishment to only rows for these enterprises
        CREATE UNLOGGED TABLE public.timeline_establishment_filtered AS
        SELECT tes.*
        FROM public.timeline_establishment tes
        WHERE tes.enterprise_id = ANY(v_unit_ids);

        -- Create index for the join
        CREATE INDEX ON public.timeline_establishment_filtered (enterprise_id, valid_from, valid_until);
        ANALYZE public.timeline_establishment_filtered;

        -- Delete existing rows for these units
        DELETE FROM public.timeline_enterprise
        WHERE unit_type = 'enterprise' AND unit_id = ANY(v_unit_ids);

        -- Insert using pre-filtered temp tables
        -- This is the timeline_enterprise_def query but using temp tables
        INSERT INTO public.timeline_enterprise
        WITH aggregation AS (
            SELECT ten.enterprise_id,
                ten.valid_from,
                ten.valid_until,
                public.array_distinct_concat(sds.ids) AS data_source_ids,
                public.array_distinct_concat(COALESCE(array_cat(tlu.related_establishment_ids, tes.related_establishment_ids), tlu.related_establishment_ids, tes.related_establishment_ids)) AS related_establishment_ids,
                public.array_distinct_concat(COALESCE(array_cat(tlu.excluded_establishment_ids, tes.excluded_establishment_ids), tlu.excluded_establishment_ids, tes.excluded_establishment_ids)) AS excluded_establishment_ids,
                public.array_distinct_concat(COALESCE(array_cat(tlu.included_establishment_ids, tes.included_establishment_ids), tlu.included_establishment_ids, tes.included_establishment_ids)) AS included_establishment_ids,
                public.array_distinct_concat(tlu.related_legal_unit_ids) AS related_legal_unit_ids,
                public.array_distinct_concat(tlu.excluded_legal_unit_ids) AS excluded_legal_unit_ids,
                public.array_distinct_concat(tlu.included_legal_unit_ids) AS included_legal_unit_ids,
                COALESCE(public.jsonb_stats_merge_agg(COALESCE(public.jsonb_stats_merge(tlu.stats_summary, tes.stats_summary), tlu.stats_summary, tes.stats_summary)), '{}'::jsonb) AS stats_summary
            FROM (
                SELECT t.unit_type,
                    t.unit_id,
                    t.valid_from,
                    t.valid_until,
                    en.id,
                    en.enabled,
                    en.short_name,
                    en.edit_comment,
                    en.edit_by_user_id,
                    en.edit_at,
                    en.id AS enterprise_id
                FROM pg_temp.timesegments_filtered t
                JOIN pg_temp.enterprise_filtered en ON t.unit_type = 'enterprise'::public.statistical_unit_type AND t.unit_id = en.id
                WHERE t.unit_id = ANY(v_unit_ids)
            ) ten
            -- CRITICAL FIX: Join against pre-filtered temp table instead of full timeline_legal_unit
            LEFT JOIN LATERAL (
                SELECT tlu_f.enterprise_id,
                    ten.valid_from,
                    ten.valid_until,
                    public.array_distinct_concat(tlu_f.related_establishment_ids) AS related_establishment_ids,
                    public.array_distinct_concat(tlu_f.excluded_establishment_ids) AS excluded_establishment_ids,
                    public.array_distinct_concat(tlu_f.included_establishment_ids) AS included_establishment_ids,
                    public.array_distinct_concat(tlu_f.included_establishment_ids) FILTER (WHERE tlu_f.used_for_counting) AS counted_establishment_ids,
                    array_agg(DISTINCT tlu_f.legal_unit_id) AS related_legal_unit_ids,
                    array_agg(DISTINCT tlu_f.legal_unit_id) FILTER (WHERE NOT tlu_f.used_for_counting) AS excluded_legal_unit_ids,
                    array_agg(DISTINCT tlu_f.legal_unit_id) FILTER (WHERE tlu_f.used_for_counting) AS included_legal_unit_ids,
                    public.jsonb_stats_merge_agg(tlu_f.stats_summary) FILTER (WHERE tlu_f.used_for_counting) AS stats_summary
                FROM public.timeline_legal_unit_filtered tlu_f
                WHERE tlu_f.enterprise_id = ten.enterprise_id
                  AND public.from_until_overlaps(ten.valid_from, ten.valid_until, tlu_f.valid_from, tlu_f.valid_until)
                GROUP BY tlu_f.enterprise_id, ten.valid_from, ten.valid_until
            ) tlu ON true
            -- CRITICAL FIX: Join against pre-filtered temp table instead of full timeline_establishment
            LEFT JOIN LATERAL (
                SELECT tes_f.enterprise_id,
                    ten.valid_from,
                    ten.valid_until,
                    array_agg(DISTINCT tes_f.establishment_id) AS related_establishment_ids,
                    array_agg(DISTINCT tes_f.establishment_id) FILTER (WHERE NOT tes_f.used_for_counting) AS excluded_establishment_ids,
                    array_agg(DISTINCT tes_f.establishment_id) FILTER (WHERE tes_f.used_for_counting) AS included_establishment_ids,
                    public.jsonb_stats_merge_agg(tes_f.stats_summary) FILTER (WHERE tes_f.used_for_counting) AS stats_summary
                FROM public.timeline_establishment_filtered tes_f
                WHERE tes_f.enterprise_id = ten.enterprise_id
                  AND public.from_until_overlaps(ten.valid_from, ten.valid_until, tes_f.valid_from, tes_f.valid_until)
                GROUP BY tes_f.enterprise_id, ten.valid_from, ten.valid_until
            ) tes ON true
            -- The sources of the statistic values its stats_summary rolls up: counted legal units', their counted
            -- establishments' and its counted establishments without a legal unit (wv4pmt).
            LEFT JOIN LATERAL (
                SELECT public.stat_data_source_ids(legal_unit_ids => tlu.included_legal_unit_ids, establishment_ids => array_cat(tlu.counted_establishment_ids, tes.included_establishment_ids), valid_from => ten.valid_from, valid_until => ten.valid_until) AS ids
            ) sds ON true
            GROUP BY ten.enterprise_id, ten.valid_from, ten.valid_until
        ), enterprise_with_primary_and_aggregation AS (
            SELECT
                ds_all.ids AS data_source_ids,
                public.data_source_codes(ds_all.ids) AS data_source_codes,
                basis.unit_type,
                basis.unit_id,
                basis.valid_from,
                basis.valid_to,
                basis.valid_until,
                basis.name,
                basis.birth_date,
                basis.death_date,
                basis.search,
                basis.primary_activity_category_id,
                basis.primary_activity_category_path,
                basis.primary_activity_category_code,
                basis.secondary_activity_category_id,
                basis.secondary_activity_category_path,
                basis.secondary_activity_category_code,
                basis.activity_category_paths,
                basis.sector_id,
                basis.sector_path,
                basis.sector_code,
                basis.sector_name,
                basis.legal_form_id,
                basis.legal_form_code,
                basis.legal_form_name,
                basis.physical_address_part1,
                basis.physical_address_part2,
                basis.physical_address_part3,
                basis.physical_postcode,
                basis.physical_postplace,
                basis.physical_region_id,
                basis.physical_region_path,
                basis.physical_region_code,
                basis.physical_country_id,
                basis.physical_country_iso_2,
                basis.latitude,
                basis.longitude,
                basis.altitude,
                basis.domestic,
                basis.postal_address_part1,
                basis.postal_address_part2,
                basis.postal_address_part3,
                basis.postal_postcode,
                basis.postal_postplace,
                basis.postal_region_id,
                basis.postal_region_path,
                basis.postal_region_code,
                basis.postal_country_id,
                basis.postal_country_iso_2,
                basis.web_address,
                basis.email_address,
                basis.phone_number,
                basis.landline,
                basis.mobile_number,
                basis.fax_number,
                basis.unit_size_id,
                basis.unit_size_code,
                basis.status_id,
                basis.status_code,
                basis.used_for_counting,
                basis.last_edit_comment,
                basis.last_edit_by_user_id,
                basis.last_edit_at,
                basis.has_legal_unit,
                aggregation.related_establishment_ids,
                aggregation.excluded_establishment_ids,
                aggregation.included_establishment_ids,
                aggregation.related_legal_unit_ids,
                aggregation.excluded_legal_unit_ids,
                aggregation.included_legal_unit_ids,
                basis.enterprise_id,
                basis.primary_establishment_id,
                basis.primary_legal_unit_id,
                CASE WHEN basis.used_for_counting THEN aggregation.stats_summary ELSE '{}'::jsonb END AS stats_summary
            FROM (
                SELECT
                    t.unit_type,
                    t.unit_id,
                    t.valid_from,
                    (t.valid_until - '1 day'::interval)::date AS valid_to,
                    t.valid_until,
                    COALESCE(NULLIF(en.short_name::text, ''::text), plu.name::text, pes.name::text) AS name,
                    COALESCE(plu.birth_date, pes.birth_date) AS birth_date,
                    COALESCE(plu.death_date, pes.death_date) AS death_date,
                    to_tsvector('simple'::regconfig, COALESCE(NULLIF(en.short_name::text, ''::text), plu.name::text, pes.name::text)) AS search,
                    COALESCE(plu.primary_activity_category_id, pes.primary_activity_category_id) AS primary_activity_category_id,
                    COALESCE(plu.primary_activity_category_path, pes.primary_activity_category_path) AS primary_activity_category_path,
                    COALESCE(plu.primary_activity_category_code, pes.primary_activity_category_code) AS primary_activity_category_code,
                    COALESCE(plu.secondary_activity_category_id, pes.secondary_activity_category_id) AS secondary_activity_category_id,
                    COALESCE(plu.secondary_activity_category_path, pes.secondary_activity_category_path) AS secondary_activity_category_path,
                    COALESCE(plu.secondary_activity_category_code, pes.secondary_activity_category_code) AS secondary_activity_category_code,
                    COALESCE(plu.activity_category_paths, pes.activity_category_paths) AS activity_category_paths,
                    COALESCE(plu.sector_id, pes.sector_id) AS sector_id,
                    COALESCE(plu.sector_path, pes.sector_path) AS sector_path,
                    COALESCE(plu.sector_code, pes.sector_code) AS sector_code,
                    COALESCE(plu.sector_name, pes.sector_name) AS sector_name,
                    COALESCE(plu.data_source_ids, pes.data_source_ids) AS data_source_ids,
                    COALESCE(plu.data_source_codes, pes.data_source_codes) AS data_source_codes,
                    COALESCE(plu.legal_form_id, pes.legal_form_id) AS legal_form_id,
                    COALESCE(plu.legal_form_code, pes.legal_form_code) AS legal_form_code,
                    COALESCE(plu.legal_form_name, pes.legal_form_name) AS legal_form_name,
                    COALESCE(plu.physical_address_part1, pes.physical_address_part1) AS physical_address_part1,
                    COALESCE(plu.physical_address_part2, pes.physical_address_part2) AS physical_address_part2,
                    COALESCE(plu.physical_address_part3, pes.physical_address_part3) AS physical_address_part3,
                    COALESCE(plu.physical_postcode, pes.physical_postcode) AS physical_postcode,
                    COALESCE(plu.physical_postplace, pes.physical_postplace) AS physical_postplace,
                    COALESCE(plu.physical_region_id, pes.physical_region_id) AS physical_region_id,
                    COALESCE(plu.physical_region_path, pes.physical_region_path) AS physical_region_path,
                    COALESCE(plu.physical_region_code, pes.physical_region_code) AS physical_region_code,
                    COALESCE(plu.physical_country_id, pes.physical_country_id) AS physical_country_id,
                    COALESCE(plu.physical_country_iso_2, pes.physical_country_iso_2) AS physical_country_iso_2,
                    COALESCE(plu.latitude, pes.latitude) AS latitude,
                    COALESCE(plu.longitude, pes.longitude) AS longitude,
                    COALESCE(plu.altitude, pes.altitude) AS altitude,
                    COALESCE(plu.domestic, pes.domestic) AS domestic,
                    COALESCE(plu.postal_address_part1, pes.postal_address_part1) AS postal_address_part1,
                    COALESCE(plu.postal_address_part2, pes.postal_address_part2) AS postal_address_part2,
                    COALESCE(plu.postal_address_part3, pes.postal_address_part3) AS postal_address_part3,
                    COALESCE(plu.postal_postcode, pes.postal_postcode) AS postal_postcode,
                    COALESCE(plu.postal_postplace, pes.postal_postplace) AS postal_postplace,
                    COALESCE(plu.postal_region_id, pes.postal_region_id) AS postal_region_id,
                    COALESCE(plu.postal_region_path, pes.postal_region_path) AS postal_region_path,
                    COALESCE(plu.postal_region_code, pes.postal_region_code) AS postal_region_code,
                    COALESCE(plu.postal_country_id, pes.postal_country_id) AS postal_country_id,
                    COALESCE(plu.postal_country_iso_2, pes.postal_country_iso_2) AS postal_country_iso_2,
                    COALESCE(plu.web_address, pes.web_address) AS web_address,
                    COALESCE(plu.email_address, pes.email_address) AS email_address,
                    COALESCE(plu.phone_number, pes.phone_number) AS phone_number,
                    COALESCE(plu.landline, pes.landline) AS landline,
                    COALESCE(plu.mobile_number, pes.mobile_number) AS mobile_number,
                    COALESCE(plu.fax_number, pes.fax_number) AS fax_number,
                    COALESCE(plu.unit_size_id, pes.unit_size_id) AS unit_size_id,
                    COALESCE(plu.unit_size_code, pes.unit_size_code) AS unit_size_code,
                    COALESCE(plu.status_id, pes.status_id) AS status_id,
                    COALESCE(plu.status_code, pes.status_code) AS status_code,
                    COALESCE(plu.used_for_counting, pes.used_for_counting, false) AS used_for_counting,
                    last_edit.edit_comment AS last_edit_comment,
                    last_edit.edit_by_user_id AS last_edit_by_user_id,
                    last_edit.edit_at AS last_edit_at,
                    plu.legal_unit_id IS NOT NULL AS has_legal_unit,
                    en.id AS enterprise_id,
                    pes.establishment_id AS primary_establishment_id,
                    plu.legal_unit_id AS primary_legal_unit_id
                FROM pg_temp.timesegments_filtered t
                JOIN pg_temp.enterprise_filtered en ON t.unit_type = 'enterprise'::public.statistical_unit_type AND t.unit_id = en.id
                -- Use temp table for primary legal unit lookup
                LEFT JOIN LATERAL (
                    SELECT tlu_f.*
                    FROM public.timeline_legal_unit_filtered tlu_f
                    WHERE tlu_f.enterprise_id = en.id
                      AND tlu_f.primary_for_enterprise = true
                      AND public.from_until_overlaps(t.valid_from, t.valid_until, tlu_f.valid_from, tlu_f.valid_until)
                    ORDER BY tlu_f.valid_from DESC, tlu_f.legal_unit_id DESC
                    LIMIT 1
                ) plu ON true
                -- Use temp table for primary establishment lookup
                LEFT JOIN LATERAL (
                    SELECT tes_f.*
                    FROM public.timeline_establishment_filtered tes_f
                    WHERE tes_f.enterprise_id = en.id
                      AND tes_f.primary_for_enterprise = true
                      AND public.from_until_overlaps(t.valid_from, t.valid_until, tes_f.valid_from, tes_f.valid_until)
                    ORDER BY tes_f.valid_from DESC, tes_f.establishment_id DESC
                    LIMIT 1
                ) pes ON true
                -- Pick the most recent edit from enterprise, primary legal unit, or primary establishment
                LEFT JOIN LATERAL (
                    SELECT all_edits.edit_comment,
                           all_edits.edit_by_user_id,
                           all_edits.edit_at
                    FROM ( VALUES
                        (en.edit_comment, en.edit_by_user_id, en.edit_at),
                        (plu.last_edit_comment, plu.last_edit_by_user_id, plu.last_edit_at),
                        (pes.last_edit_comment, pes.last_edit_by_user_id, pes.last_edit_at)
                    ) all_edits(edit_comment, edit_by_user_id, edit_at)
                    WHERE all_edits.edit_at IS NOT NULL
                    ORDER BY all_edits.edit_at DESC
                    LIMIT 1
                ) last_edit ON true
                WHERE t.unit_id = ANY(v_unit_ids)
            ) basis
            JOIN aggregation ON basis.enterprise_id = aggregation.enterprise_id
                AND basis.valid_from = aggregation.valid_from
                AND basis.valid_until = aggregation.valid_until
            -- What it shows from its primary legal unit (or primary establishment without one), and its rolled-up statistics (wv4pmt).
            LEFT JOIN LATERAL (
                SELECT array_agg(DISTINCT ids.id ORDER BY ids.id) AS ids
                FROM (
                    SELECT unnest(public.unit_value_data_source_ids(legal_unit_id => basis.primary_legal_unit_id, establishment_id => CASE WHEN basis.primary_legal_unit_id IS NULL THEN basis.primary_establishment_id END, valid_from => basis.valid_from, valid_until => basis.valid_until)) AS id
                    UNION ALL
                    SELECT unnest(aggregation.data_source_ids) AS id
                ) ids
            ) ds_all ON true
        )
        SELECT
            unit_type,
            unit_id,
            valid_from,
            valid_to,
            valid_until,
            name,
            birth_date,
            death_date,
            search,
            primary_activity_category_id,
            primary_activity_category_path,
            primary_activity_category_code,
            secondary_activity_category_id,
            secondary_activity_category_path,
            secondary_activity_category_code,
            activity_category_paths,
            sector_id,
            sector_path,
            sector_code,
            sector_name,
            data_source_ids,
            data_source_codes,
            legal_form_id,
            legal_form_code,
            legal_form_name,
            physical_address_part1,
            physical_address_part2,
            physical_address_part3,
            physical_postcode,
            physical_postplace,
            physical_region_id,
            physical_region_path,
            physical_region_code,
            physical_country_id,
            physical_country_iso_2,
            latitude,
            longitude,
            altitude,
            domestic,
            postal_address_part1,
            postal_address_part2,
            postal_address_part3,
            postal_postcode,
            postal_postplace,
            postal_region_id,
            postal_region_path,
            postal_region_code,
            postal_country_id,
            postal_country_iso_2,
            web_address,
            email_address,
            phone_number,
            landline,
            mobile_number,
            fax_number,
            unit_size_id,
            unit_size_code,
            status_id,
            status_code,
            used_for_counting,
            last_edit_comment,
            last_edit_by_user_id,
            last_edit_at,
            has_legal_unit,
            related_establishment_ids,
            excluded_establishment_ids,
            included_establishment_ids,
            related_legal_unit_ids,
            excluded_legal_unit_ids,
            included_legal_unit_ids,
            ARRAY[enterprise_id] AS related_enterprise_ids,
            ARRAY[]::integer[] AS excluded_enterprise_ids,
            CASE WHEN used_for_counting THEN ARRAY[enterprise_id] ELSE ARRAY[]::integer[] END AS included_enterprise_ids,
            enterprise_id,
            primary_establishment_id,
            primary_legal_unit_id,
            stats_summary
        FROM enterprise_with_primary_and_aggregation
        ORDER BY unit_type, unit_id, valid_from;

        -- Clean up staging tables (silent, no NOTICE)
        PERFORM set_config('client_min_messages', 'warning', true);
        DROP TABLE IF EXISTS public.timeline_legal_unit_filtered;
        DROP TABLE IF EXISTS public.timeline_establishment_filtered;
        DROP TABLE IF EXISTS pg_temp.timesegments_filtered;
        DROP TABLE IF EXISTS pg_temp.enterprise_filtered;
        PERFORM set_config('client_min_messages', 'notice', true);
    END IF;
END;
$procedure$
;

-- Every unit's stored data sources were built by the old rule: rebuild timelines, statistical_unit
-- and the reports from them after this migration commits; no-op on an empty database.
SELECT worker.enqueue_derive_statistical_unit_all();

END;
