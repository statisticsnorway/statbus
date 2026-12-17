-- Migration 20261217164611: region kinds are regular, auxiliary and missing (5necw2)
BEGIN;

-- The kinds are named for what a region code is to a unit: a regular region, an auxiliary code
-- outside any region, or the list's marker for no region (owner 2026-12-17).
ALTER TYPE public.region_kind RENAME VALUE 'place' TO 'regular';
ALTER TYPE public.region_kind RENAME VALUE 'no_place' TO 'auxiliary';
ALTER TYPE public.region_kind RENAME VALUE 'unknown' TO 'missing';
ALTER TABLE public.region ALTER COLUMN kind SET DEFAULT 'regular';

COMMENT ON TYPE public.region_kind IS
  'What a region code is to a unit (5necw2). regular: a region of the country, which can have a centre and be shown on a map. auxiliary: a real code of the official list outside any region (Norway: continental shelf, sea areas, air space, abroad); a unit on it has it as its region, and it has no centre. missing: the list''s marker for no region (Norway: 99 and 99.99 Uoppgitt); the import stores a unit given it with no region (import.analyse_location), so search, the map and the missing_region check see a unit with no region, and no location names it (admin.location_region_is_not_missing). The region upload file says it per code (column kind), so each country sets its own.';
COMMENT ON COLUMN public.region.kind IS
  'What this region code is to a unit (public.region_kind): regular, auxiliary or missing. Defaults to regular, the meaning every region had before the kind existed, so a file without a kind column and the regions stored before keep it.';
COMMENT ON VIEW public.region_upload IS
  'Upload of regions by path, with name, and optionally latitude, longitude, altitude and kind (public.region_kind: regular, auxiliary, missing). Each row adds or changes one region; columns a row leaves out or empty keep what is stored, so a file of path and coordinate columns adds points to the regions already listed, and a new region without a kind is regular (admin.region_upload_upsert).';

-- No location names a region of kind missing: the import stores that code as no region
-- (import.analyse_location), so a unit with no region is one thing everywhere it is read.
CREATE FUNCTION admin.location_region_is_not_missing()
 RETURNS trigger
 LANGUAGE plpgsql
AS $location_region_is_not_missing$
BEGIN
    IF EXISTS (SELECT 1 FROM public.region AS r
                WHERE r.id = NEW.region_id AND r.kind = 'missing'::public.region_kind) THEN
        RAISE EXCEPTION 'Region % is the marker for no region (kind missing): store the location with no region instead',
            (SELECT r.code FROM public.region AS r WHERE r.id = NEW.region_id)
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$location_region_is_not_missing$;
COMMENT ON FUNCTION admin.location_region_is_not_missing() IS
  'Refuses a location that names a region of kind missing (public.region_kind): that code means no region, which a location stores as region_id NULL.';
CREATE TRIGGER location_region_is_not_missing
  BEFORE INSERT OR UPDATE OF region_id ON public.location
  FOR EACH ROW WHEN (NEW.region_id IS NOT NULL)
  EXECUTE FUNCTION admin.location_region_is_not_missing();

-- A region becomes missing only while no location names it: the locations would otherwise name a
-- marker for no region. The region upload reports the refusal for its row.
CREATE FUNCTION admin.region_missing_is_unused()
 RETURNS trigger
 LANGUAGE plpgsql
AS $region_missing_is_unused$
DECLARE
    v_locations bigint;
BEGIN
    SELECT count(*) INTO v_locations FROM public.location AS l WHERE l.region_id = NEW.id;
    IF v_locations > 0 THEN
        -- OLD.code: a generated column is computed after BEFORE triggers.
        RAISE EXCEPTION 'Region % is named by % location(s), so it can''t become missing (no region). Keep its kind, or first import those units with another region code',
            OLD.code, v_locations
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$region_missing_is_unused$;
COMMENT ON FUNCTION admin.region_missing_is_unused() IS
  'Refuses a region becoming kind missing while a location names it (admin.location_region_is_not_missing holds the other side).';
CREATE TRIGGER region_missing_is_unused
  BEFORE UPDATE OF kind ON public.region
  FOR EACH ROW WHEN (NEW.kind = 'missing'::public.region_kind AND OLD.kind IS DISTINCT FROM NEW.kind)
  EXECUTE FUNCTION admin.region_missing_is_unused();

CREATE OR REPLACE FUNCTION admin.region_upload_upsert()
 RETURNS trigger
 LANGUAGE plpgsql
 SET enable_seqscan TO 'off'
AS $function$
DECLARE
    new_jsonb JSONB := to_jsonb(NEW);
    maybe_parent_id int := NULL;
    v_version_id int;
    row RECORD;
    new_typed RECORD;
    fields_with_error JSONB := '{}'::jsonb;
    v_existing public.region%ROWTYPE;
    v_name text := NULLIF(btrim(NEW.name), '');
    v_moves_centre boolean;
    v_kind public.region_kind;
BEGIN
  -- Get the current region version: prefer settings, fall back to the current enabled version
  SELECT region_version_id INTO v_version_id FROM public.settings;
  IF v_version_id IS NULL THEN
      SELECT id INTO v_version_id
        FROM public.region_version
       WHERE enabled AND lasts_to IS NULL;
  END IF;
  IF v_version_id IS NULL THEN
      RAISE EXCEPTION 'No current region version found (settings.region_version_id is not set and no enabled version with lasts_to IS NULL exists)';
  END IF;

  SELECT NULL::public.ltree AS path
       , NULL::numeric(9, 6) AS latitude
       , NULL::numeric(9, 6) AS longitude
       , NULL::numeric(6, 1) AS altitude
       INTO new_typed;

    SELECT ltree_value    , updated_fields_with_error
    INTO   new_typed.path, fields_with_error
    FROM   admin.type_ltree_field(new_jsonb, 'path', fields_with_error);

    SELECT numeric_value            , updated_fields_with_error
    INTO   new_typed.latitude, fields_with_error
    FROM   admin.type_numeric_field(new_jsonb, 'latitude', 9, 6, fields_with_error);

    SELECT numeric_value             , updated_fields_with_error
    INTO   new_typed.longitude, fields_with_error
    FROM   admin.type_numeric_field(new_jsonb, 'longitude', 9, 6, fields_with_error);

    SELECT numeric_value            , updated_fields_with_error
    INTO   new_typed.altitude, fields_with_error
    FROM   admin.type_numeric_field(new_jsonb, 'altitude', 6, 1, fields_with_error);

    -- Validate path format and find parent (scoped to same version)
    IF public.nlevel(new_typed.path) > 1 THEN
        SELECT id INTO maybe_parent_id
          FROM public.region
         WHERE path OPERATOR(public.=) public.subltree(new_typed.path, 0, public.nlevel(new_typed.path) - 1)
           AND version_id = v_version_id;

        IF NOT FOUND THEN
            fields_with_error := fields_with_error || jsonb_build_object('path',
                format('Could not find parent for path %s', new_typed.path));
            RAISE EXCEPTION 'Invalid data: %', fields_with_error;
        END IF;
        RAISE DEBUG 'maybe_parent_id %', maybe_parent_id;
    END IF;

    -- The stored region, if any: what the file leaves out is kept from it.
    SELECT * INTO v_existing
      FROM public.region
     WHERE version_id = v_version_id
       AND path OPERATOR(public.=) new_typed.path;
    IF v_existing.id IS NULL AND v_name IS NULL THEN
        fields_with_error := fields_with_error || jsonb_build_object('name',
            format('A new region needs a name (path %s is not in the region list yet)', new_typed.path));
    END IF;
    v_moves_centre := new_typed.latitude IS NOT NULL OR new_typed.longitude IS NOT NULL;
    -- The kind the row gives (public.region_kind); an empty cell keeps the stored one.
    IF NULLIF(btrim(new_jsonb->>'kind'), '') IS NOT NULL THEN
        IF btrim(new_jsonb->>'kind') = ANY (enum_range(NULL::public.region_kind)::text[]) THEN
            v_kind := btrim(new_jsonb->>'kind')::public.region_kind;
        ELSE
            fields_with_error := fields_with_error || jsonb_build_object('kind',
                format('Kind %s is not one of regular, auxiliary, missing', btrim(new_jsonb->>'kind')));
        END IF;
    END IF;

    -- If we found any validation errors, raise them
    IF fields_with_error <> '{}'::jsonb THEN
        RAISE EXCEPTION 'Invalid data: %', jsonb_pretty(
            jsonb_build_object(
                'row', new_jsonb,
                'errors', fields_with_error
            )
        );
    END IF;

    BEGIN
        INSERT INTO public.region (path, parent_id, name, latitude, longitude, altitude, kind, version_id)
        VALUES (
            new_typed.path,
            maybe_parent_id,
            COALESCE(v_name, v_existing.name),
            CASE WHEN v_moves_centre THEN new_typed.latitude ELSE v_existing.latitude END,
            CASE WHEN v_moves_centre THEN new_typed.longitude ELSE v_existing.longitude END,
            CASE
                WHEN new_typed.altitude IS NOT NULL THEN new_typed.altitude
                WHEN v_moves_centre THEN NULL
                ELSE v_existing.altitude
            END,
            COALESCE(v_kind, v_existing.kind, 'regular'),
            v_version_id
        )
        ON CONFLICT (version_id, path)
        DO UPDATE SET
            parent_id = maybe_parent_id,
            name = EXCLUDED.name,
            latitude = EXCLUDED.latitude,
            longitude = EXCLUDED.longitude,
            altitude = EXCLUDED.altitude,
            kind = EXCLUDED.kind
        -- A row as stored writes nothing, so no change is logged for it.
        WHERE (region.parent_id, region.name, region.latitude, region.longitude, region.altitude, region.kind)
              IS DISTINCT FROM (maybe_parent_id, EXCLUDED.name, EXCLUDED.latitude, EXCLUDED.longitude, EXCLUDED.altitude, EXCLUDED.kind)
        RETURNING * INTO row;
      EXCEPTION WHEN OTHERS THEN
          RAISE EXCEPTION 'Failed to insert/update region: %', jsonb_pretty(
              jsonb_build_object(
                  'row', new_jsonb,
                  'error', SQLERRM
              )
          );
      END;
      RAISE DEBUG 'UPSERTED %', to_json(row);

    RETURN NULL;
END;
$function$
;

CREATE OR REPLACE FUNCTION worker.log_region_change()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_est_ids int4multirange;
    v_lu_ids int4multirange;
    v_valid_ranges datemultirange;
    v_source TEXT;
BEGIN
    -- Build source query based on operation. An UPDATE reaches the units only through a region
    -- whose path changed: units carry the region's path and code (code is generated from path),
    -- not its name or centre. A kind never reaches a unit: no location names a region of kind
    -- missing (admin.location_region_is_not_missing). region_used reads the current name from
    -- public.region.
    CASE TG_OP
        WHEN 'INSERT' THEN v_source := 'SELECT * FROM new_rows';
        WHEN 'DELETE' THEN v_source := 'SELECT * FROM old_rows';
        WHEN 'UPDATE' THEN
            v_source := 'SELECT o.* FROM old_rows AS o JOIN new_rows AS n ON n.id = o.id'
                     || ' WHERE n.path OPERATOR(public.<>) o.path';
        ELSE RAISE EXCEPTION 'log_region_change: unsupported operation %', TG_OP;
    END CASE;

    -- Find affected units by joining region → location
    EXECUTE format(
        $SQL$
        SELECT
            COALESCE(range_agg(int4range(l.establishment_id, l.establishment_id, '[]')) FILTER (WHERE l.establishment_id IS NOT NULL), '{}'::int4multirange),
            COALESCE(range_agg(int4range(l.legal_unit_id, l.legal_unit_id, '[]')) FILTER (WHERE l.legal_unit_id IS NOT NULL), '{}'::int4multirange),
            COALESCE(range_agg(l.valid_range) FILTER (WHERE l.valid_range IS NOT NULL), '{}'::datemultirange)
        FROM (%s) AS affected_regions
        JOIN public.location AS l ON l.region_id = affected_regions.id
        $SQL$,
        v_source
    ) INTO v_est_ids, v_lu_ids, v_valid_ranges;

    IF v_est_ids != '{}'::int4multirange
       OR v_lu_ids != '{}'::int4multirange THEN
        INSERT INTO worker.base_change_log (establishment_ids, legal_unit_ids, enterprise_ids, power_group_ids, valid_ranges)
        VALUES (v_est_ids, v_lu_ids, '{}'::int4multirange, '{}'::int4multirange, v_valid_ranges);

        PERFORM worker.publish_base_change_wakeup();
    END IF;

    RETURN NULL;
END;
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
            phr.id AS physical_region_id,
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
    phr.id AS physical_region_id,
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

CREATE OR REPLACE PROCEDURE import.analyse_location(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    v_sql TEXT;
    v_error_json_expr_sql TEXT; -- For dt.error (fatal) - though this step makes them non-fatal
    v_warnings_json_expr_sql TEXT; -- For dt.warnings (non-fatal)
    v_error_keys_to_clear_arr TEXT[];
    v_warning_keys_to_clear_arr TEXT[];
    v_skipped_update_count INT;
    error_message TEXT;
    v_error_condition_sql TEXT; -- For non-fatal warnings
    v_fatal_error_condition_sql TEXT; -- For fatal errors like missing country
    v_fatal_error_json_expr_sql TEXT; -- For fatal error messages
    v_address_present_condition_sql TEXT; -- To check if any address part is present
    v_default_country_id INT; -- Default country from settings for region validation
    -- The country a row states: its country code, else the domestic country its region implies; never
    -- a default (owner 2026-12-02 09:34). Defined once (branch-agnostic), as each call writes both
    -- physical_country_id and postal_country_id.
    v_physical_country_id_expr TEXT;
    v_postal_country_id_expr TEXT;

    -- For coordinate validation
    v_coord_cast_error_json_expr_sql TEXT;
    v_coord_range_error_json_expr_sql TEXT;
    v_postal_coord_present_error_json_expr_sql TEXT := $$'{}'::jsonb$$; -- Default to SQL literal for empty JSONB
    v_coord_invalid_value_json_expr_sql TEXT;
    v_any_coord_error_condition_sql TEXT;
    -- The unit id column of the job's mode, to find the unit's stored location.
    v_unit_id_column TEXT;
    -- What a row asks of the unit's stored location of this step's type (import.location_row_sql).
    v_rule jsonb;
    v_prefix TEXT;
    -- The refusals of the location rules, as SQL over the data row and its lookups.
    v_location_rule_sql TEXT;
    v_location_rule_json_sql TEXT;
    -- An unknown region or country code in a column this job clears (Empty clears) refuses the row.
    v_unknown_cleared_code_sql TEXT;
    v_unknown_cleared_code_json_sql TEXT;
BEGIN
    RAISE DEBUG '[Job %] analyse_location (Batch) for step_code %: Starting analysis for batch_seq %', p_job_id, p_step_code, p_batch_seq;

    -- Load default country from settings for region validation - FAIL FAST if not configured.
    -- This is the foundation for both region-context checks and country defaulting (below).
    SELECT country_id INTO v_default_country_id FROM public.settings LIMIT 1;
    IF v_default_country_id IS NULL THEN
        RAISE EXCEPTION '[Job %] analyse_location: No country_id configured in settings table. System must be configured with a default country before processing location data. Run getting-started setup first.', p_job_id;
    END IF;

    -- Validate that the country_id actually exists in the country table
    IF NOT EXISTS (SELECT 1 FROM public.country WHERE id = v_default_country_id) THEN
        RAISE EXCEPTION '[Job %] analyse_location: Invalid country_id % in settings table. Country does not exist in country table.', p_job_id, v_default_country_id;
    END IF;

    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    -- Find the step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] analyse_location: Step with code % not found in snapshot.', p_job_id, p_step_code;
    END IF;

    RAISE DEBUG '[Job %] analyse_location: Processing for target % (code: %, priority %)', p_job_id, v_step.name, v_step.code, v_step.priority;

    -- Branch-agnostic defaulting expressions for the UPDATE clause. Both branches write
    -- both physical_country_id and postal_country_id (legacy of the unified UPDATE), so
    -- defaulting must reference each column's OWN address-present condition independently.
    v_physical_country_id_expr := format($$
        CASE WHEN l.resolved_physical_country_id IS NULL AND (l.resolved_physical_region_id IS NOT NULL OR l.physical_region_missing)
             THEN %1$L::INTEGER
             ELSE l.resolved_physical_country_id
        END
    $$, v_default_country_id);
    v_postal_country_id_expr := format($$
        CASE WHEN l.resolved_postal_country_id IS NULL AND (l.resolved_postal_region_id IS NOT NULL OR l.postal_region_missing)
             THEN %1$L::INTEGER
             ELSE l.resolved_postal_country_id
        END
    $$, v_default_country_id);

    IF p_step_code = 'physical_location' THEN
        v_error_keys_to_clear_arr := ARRAY[
            'physical_region_code_raw',
            'physical_country_iso_2_raw',
            'latitude_raw', -- Error key for latitude issues
            'longitude_raw', -- Error key for longitude issues
            'altitude_raw' -- Error key for altitude issues
        ];
        v_warning_keys_to_clear_arr := ARRAY['physical_region_code_raw', 'physical_country_iso_2_raw', 'latitude_raw', 'longitude_raw', 'altitude_raw'];
        v_address_present_condition_sql := $$
            (NULLIF(dt.physical_address_part1_raw, '') IS NOT NULL OR NULLIF(dt.physical_address_part2_raw, '') IS NOT NULL OR NULLIF(dt.physical_address_part3_raw, '') IS NOT NULL OR
             NULLIF(dt.physical_postcode_raw, '') IS NOT NULL OR NULLIF(dt.physical_postplace_raw, '') IS NOT NULL OR NULLIF(dt.physical_region_code_raw, '') IS NOT NULL)
        $$;
        -- Fatal conditions (mutually exclusive on a single row):
        --   (a) Country code supplied + invalid + address present → unprincipled, can't store.
        --   (b) Region supplied + country resolved as foreign → unprincipled (region is domestic-only).
        --   The location rules (import.location_row_sql) are added for both types below.
        v_fatal_error_condition_sql := format($$(
            (%2$s AND NULLIF(dt.physical_country_iso_2_raw, '') IS NOT NULL AND l.resolved_physical_country_id IS NULL)
            OR
            (dt.physical_region_code_raw IS NOT NULL AND NOT l.physical_region_missing AND l.resolved_physical_country_id IS NOT NULL AND l.resolved_physical_country_id IS DISTINCT FROM %1$L)
        )$$, v_default_country_id, v_address_present_condition_sql);
        v_fatal_error_json_expr_sql := format($$
            jsonb_strip_nulls(jsonb_build_object(
                'physical_country_iso_2_raw',
                CASE WHEN (%2$s AND NULLIF(dt.physical_country_iso_2_raw, '') IS NOT NULL AND l.resolved_physical_country_id IS NULL)
                     THEN 'Country is required and must be valid when other physical address details are provided.'
                     ELSE NULL END,
                'physical_region_code_raw',
                CASE WHEN (dt.physical_region_code_raw IS NOT NULL AND NOT l.physical_region_missing AND l.resolved_physical_country_id IS NOT NULL AND l.resolved_physical_country_id IS DISTINCT FROM %1$L)
                     THEN 'Region can only be supplied for the domestic country.'
                     ELSE NULL END
            ))
        $$, v_default_country_id, v_address_present_condition_sql);
        v_error_condition_sql := format($$
            -- Invalid region codes for any country (both domestic and foreign)
            (dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_region_id IS NULL AND NOT l.physical_region_missing) OR
            -- Missing region warnings for domestic countries: either resolved-as-domestic
            -- or country-defaulted-to-domestic (source NULL + address present). The warning
            -- lives on the field that is actually missing — the region. Country defaulting
            -- itself is silent (regions exist only in the domestic country, so when a region
            -- is supplied the country is implied; when neither is supplied the country
            -- defaults silently and the missing-region warning surfaces below). A file without a
            -- region column shows no region, so it has no missing-region warning (tgy816).
            (%3$L::boolean AND (dt.physical_region_code_raw IS NULL OR l.physical_region_missing) AND (
                (l.resolved_physical_country_id IS NOT DISTINCT FROM %1$L AND l.resolved_physical_country_id IS NOT NULL)
                OR (NULLIF(dt.physical_country_iso_2_raw, '') IS NULL AND %2$s)
            )) OR
            -- Invalid country code without address (no-address case, otherwise fatal handles it).
            (dt.physical_country_iso_2_raw IS NOT NULL AND l.resolved_physical_country_id IS NULL AND NOT (%2$s)) OR
            (dt.latitude_raw IS NOT NULL AND l.latitude_error_msg IS NOT NULL) OR
            (dt.longitude_raw IS NOT NULL AND l.longitude_error_msg IS NOT NULL) OR
            (dt.altitude_raw IS NOT NULL AND l.altitude_error_msg IS NOT NULL)
        $$, v_default_country_id, v_address_present_condition_sql,
            'physical_region_code_raw' = ANY (import.listed_raw_columns(v_job)) /* %3$L: the file has a region column */);

        v_warnings_json_expr_sql := format($$
            CASE
                WHEN dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_region_id IS NULL AND NOT l.physical_region_missing THEN jsonb_build_object('physical_region_code_raw', dt.physical_region_code_raw)  -- Invalid region code
                WHEN %3$L::boolean AND (dt.physical_region_code_raw IS NULL OR l.physical_region_missing) AND (
                       (l.resolved_physical_country_id IS NOT DISTINCT FROM %1$L AND l.resolved_physical_country_id IS NOT NULL)
                       OR (NULLIF(dt.physical_country_iso_2_raw, '') IS NULL AND %2$s)
                     ) THEN jsonb_build_object('physical_region_code_raw', NULL)  -- Missing region for domestic country (resolved or defaulted)
                ELSE '{}'::jsonb
            END ||
            -- NOTE: no country_defaulted warning. The warning about absence lives on the
            -- region above — that's the actually-missing data. Country defaulting is silent
            -- because the region (when supplied) implies the country.
            CASE WHEN dt.physical_country_iso_2_raw IS NOT NULL AND l.resolved_physical_country_id IS NULL THEN jsonb_build_object('physical_country_iso_2_raw', dt.physical_country_iso_2_raw) ELSE '{}'::jsonb END ||
            CASE WHEN dt.latitude_raw IS NOT NULL AND l.latitude_error_msg IS NOT NULL THEN jsonb_build_object('latitude_raw', dt.latitude_raw) ELSE '{}'::jsonb END ||
            CASE WHEN dt.longitude_raw IS NOT NULL AND l.longitude_error_msg IS NOT NULL THEN jsonb_build_object('longitude_raw', dt.longitude_raw) ELSE '{}'::jsonb END ||
            CASE WHEN dt.altitude_raw IS NOT NULL AND l.altitude_error_msg IS NOT NULL THEN jsonb_build_object('altitude_raw', dt.altitude_raw) ELSE '{}'::jsonb END
        $$, v_default_country_id, v_address_present_condition_sql,
            'physical_region_code_raw' = ANY (import.listed_raw_columns(v_job)) /* %3$L: the file has a region column */);

        -- Coordinate error expressions for physical location
        v_coord_cast_error_json_expr_sql := $$
            jsonb_strip_nulls(
                jsonb_build_object('latitude_raw', l.latitude_error_msg) ||
                jsonb_build_object('longitude_raw', l.longitude_error_msg) ||
                jsonb_build_object('altitude_raw', l.altitude_error_msg)
            )
        $$;
        v_coord_range_error_json_expr_sql := $jsonb_expr$
            jsonb_strip_nulls(
                jsonb_build_object('latitude_raw', CASE WHEN l.resolved_typed_latitude IS NOT NULL AND (l.resolved_typed_latitude < -90 OR l.resolved_typed_latitude > 90) THEN format($$Value %1$s out of range. Expected -90 to 90.$$, l.resolved_typed_latitude::TEXT /* %1$s */) ELSE NULL END) ||
                jsonb_build_object('longitude_raw', CASE WHEN l.resolved_typed_longitude IS NOT NULL AND (l.resolved_typed_longitude < -180 OR l.resolved_typed_longitude > 180) THEN format($$Value %1$s out of range. Expected -180 to 180.$$, l.resolved_typed_longitude::TEXT /* %1$s */) ELSE NULL END) ||
                jsonb_build_object('altitude_raw', CASE WHEN l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0 THEN format($$Value %1$s cannot be negative. Expected >= 0.$$, l.resolved_typed_altitude::TEXT /* %1$s */) ELSE NULL END)
            )
        $jsonb_expr$;
        v_coord_invalid_value_json_expr_sql := $$
            jsonb_strip_nulls(
                jsonb_build_object('latitude_raw', CASE WHEN (dt.latitude_raw IS NOT NULL AND l.latitude_error_msg IS NOT NULL) OR (l.resolved_typed_latitude IS NOT NULL AND (l.resolved_typed_latitude < -90 OR l.resolved_typed_latitude > 90)) THEN dt.latitude_raw ELSE NULL END) ||
                jsonb_build_object('longitude_raw', CASE WHEN (dt.longitude_raw IS NOT NULL AND l.longitude_error_msg IS NOT NULL) OR (l.resolved_typed_longitude IS NOT NULL AND (l.resolved_typed_longitude < -180 OR l.resolved_typed_longitude > 180)) THEN dt.longitude_raw ELSE NULL END) ||
                jsonb_build_object('altitude_raw', CASE WHEN (dt.altitude_raw IS NOT NULL AND l.altitude_error_msg IS NOT NULL) OR (l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0) THEN dt.altitude_raw ELSE NULL END)
            )
        $$;
        v_any_coord_error_condition_sql := $$
            (l.latitude_error_msg IS NOT NULL) OR (l.resolved_typed_latitude IS NOT NULL AND (l.resolved_typed_latitude < -90 OR l.resolved_typed_latitude > 90)) OR
            (l.longitude_error_msg IS NOT NULL) OR (l.resolved_typed_longitude IS NOT NULL AND (l.resolved_typed_longitude < -180 OR l.resolved_typed_longitude > 180)) OR
            (l.altitude_error_msg IS NOT NULL) OR (l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0) OR
            ((NULLIF(dt.latitude_raw, '') IS NULL) <> (NULLIF(dt.longitude_raw, '') IS NULL))
        $$;
        -- A point is a pair (location's "coordinates require both latitude and longitude"): a row that
        -- gives one of latitude and longitude without the other is refused on the missing one, so it never
        -- reaches the merge, where it would fail the whole batch.
        v_coord_cast_error_json_expr_sql := v_coord_cast_error_json_expr_sql || $$ || jsonb_strip_nulls(jsonb_build_object(
                'latitude_raw', CASE WHEN NULLIF(dt.latitude_raw, '') IS NULL AND NULLIF(dt.longitude_raw, '') IS NOT NULL
                                     THEN 'A longitude needs its latitude: give both, or neither.' END,
                'longitude_raw', CASE WHEN NULLIF(dt.longitude_raw, '') IS NULL AND NULLIF(dt.latitude_raw, '') IS NOT NULL
                                      THEN 'A latitude needs its longitude: give both, or neither.' END))
        $$;

    ELSIF p_step_code = 'postal_location' THEN
        v_error_keys_to_clear_arr := ARRAY[
            'postal_region_code_raw',
            'postal_country_iso_2_raw'
        ];
        v_warning_keys_to_clear_arr := ARRAY['postal_region_code_raw', 'postal_country_iso_2_raw'];
        v_address_present_condition_sql := $$
            (NULLIF(dt.postal_address_part1_raw, '') IS NOT NULL OR NULLIF(dt.postal_address_part2_raw, '') IS NOT NULL OR NULLIF(dt.postal_address_part3_raw, '') IS NOT NULL OR
             NULLIF(dt.postal_postcode_raw, '') IS NOT NULL OR NULLIF(dt.postal_postplace_raw, '') IS NOT NULL OR NULLIF(dt.postal_region_code_raw, '') IS NOT NULL)
        $$;
        v_fatal_error_condition_sql := format($$(
            (%2$s AND NULLIF(dt.postal_country_iso_2_raw, '') IS NOT NULL AND l.resolved_postal_country_id IS NULL)
            OR
            (dt.postal_region_code_raw IS NOT NULL AND NOT l.postal_region_missing AND l.resolved_postal_country_id IS NOT NULL AND l.resolved_postal_country_id IS DISTINCT FROM %1$L)
        )$$, v_default_country_id, v_address_present_condition_sql);
        v_fatal_error_json_expr_sql := format($$
            jsonb_strip_nulls(jsonb_build_object(
                'postal_country_iso_2_raw',
                CASE WHEN (%2$s AND NULLIF(dt.postal_country_iso_2_raw, '') IS NOT NULL AND l.resolved_postal_country_id IS NULL)
                     THEN 'Country is required and must be valid when other postal address details are provided.'
                     ELSE NULL END,
                'postal_region_code_raw',
                CASE WHEN (dt.postal_region_code_raw IS NOT NULL AND NOT l.postal_region_missing AND l.resolved_postal_country_id IS NOT NULL AND l.resolved_postal_country_id IS DISTINCT FROM %1$L)
                     THEN 'Region can only be supplied for the domestic country.'
                     ELSE NULL END
            ))
        $$, v_default_country_id, v_address_present_condition_sql);
        v_error_condition_sql := format($$
            -- Invalid region codes for any country (both domestic and foreign)
            (dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_region_id IS NULL AND NOT l.postal_region_missing) OR
            -- NOTE: postal does NOT emit a domestic-NULL-region warning. Region is not required
            -- for postal addresses; absence is a principled state, not missing data.
            -- NOTE: postal does NOT emit a country-defaulted warning either. For a postal address,
            -- "no country" naturally means "domestic" — the default IS the principled valid state,
            -- not missingness. With country defaulting silent (per unified principle) and no
            -- domestic-NULL-region warning, postal stays fully silent for region/country handling.
            -- Invalid country code without address (no-address case, otherwise fatal handles it).
            (dt.postal_country_iso_2_raw IS NOT NULL AND l.resolved_postal_country_id IS NULL AND NOT (%2$s))
        $$, v_default_country_id, v_address_present_condition_sql);

        v_warnings_json_expr_sql := format($$
            CASE
                WHEN dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_region_id IS NULL AND NOT l.postal_region_missing THEN jsonb_build_object('postal_region_code_raw', dt.postal_region_code_raw)  -- Invalid region code
                -- NOTE: no domestic-NULL-region warning for postal; absence is principled.
                ELSE '{}'::jsonb
            END ||
            -- NOTE: no country-defaulted warning emission for postal either. The WRITE still
            -- defaults to settings.country_id via v_postal_country_id_expr; the defaulting
            -- is silent because absent-country-on-postal IS the principled valid state.
            CASE WHEN dt.postal_country_iso_2_raw IS NOT NULL AND l.resolved_postal_country_id IS NULL THEN jsonb_build_object('postal_country_iso_2_raw', dt.postal_country_iso_2_raw) ELSE '{}'::jsonb END
        $$, v_default_country_id, v_address_present_condition_sql);

        -- A postal address carries no position (public.location's
        -- postal_locations_cannot_have_coordinates): the postal step takes no
        -- coordinate columns, so it has no coordinate errors.
        v_coord_cast_error_json_expr_sql := $$'{}'::jsonb$$;
        v_coord_range_error_json_expr_sql := $$'{}'::jsonb$$;
        v_coord_invalid_value_json_expr_sql := $$'{}'::jsonb$$;
        v_any_coord_error_condition_sql := $$false$$;

    ELSE
        RAISE EXCEPTION '[Job %] analyse_location: Invalid p_step_code provided: %. Expected ''physical_location'' or ''postal_location''.', p_job_id, p_step_code;
    END IF;

    -- dbmsxy 1b, the location rules (owner 2026-12-02 09:34, tgy816 2026-12-04 17:24), as
    -- import.process_location applies them: under Empty clears the country can't be emptied while other
    -- values stay; a region for a location stored abroad needs the country too. Each refuses the row,
    -- naming the columns. A stretch the row adds with no country and no region takes the domestic
    -- country, the location.country_id default; its missing region is the row's warning.
    v_prefix := replace(p_step_code, '_location', '');
    v_rule := import.location_row_sql(v_job, p_step_code, 'bd');
    v_location_rule_sql := '(l.country_emptied OR l.region_abroad)';
    v_location_rule_json_sql := format($$jsonb_strip_nulls(jsonb_build_object(%1$L,
        CASE WHEN l.country_emptied THEN %2$L
             WHEN l.region_abroad THEN %3$L END))$$,
        v_prefix || '_country_iso_2_raw' /* %1$L */,
        format('The country can''t be emptied: give %1$s_country_iso_2 or %1$s_region_code, or empty every column of the %1$s location to remove it.', v_prefix) /* %2$L */,
        format('The %1$s location is stored in another country: give %1$s_country_iso_2 with the region.', v_prefix) /* %3$L */);
    v_fatal_error_condition_sql := format('(%s OR %s)', v_fatal_error_condition_sql, v_location_rule_sql);
    -- The specific refusals above (an unknown country, a region abroad) name the cell to fix, so they win
    -- over the rule's message on the same column.
    v_fatal_error_json_expr_sql := format('(CASE WHEN %2$s THEN %3$s ELSE ''{}''::jsonb END || %1$s)',
                                          v_fatal_error_json_expr_sql, v_location_rule_sql, v_location_rule_json_sql);

    -- dbmsxy 1b: an unknown region or country code under Empty clears refuses the row (owner
    -- 2026-12-01 22:02): the merge would clear the stored region or country because of a typo. Under
    -- Empty keeps it is a warning (v_error_condition_sql). The columns a job clears are
    -- import.columns_whose_empty_cell_clears.
    v_unknown_cleared_code_sql := format($$(
        (%1$L::boolean AND NULLIF(dt.%3$I, '') IS NOT NULL AND l.%5$I IS NULL AND NOT l.%7$I)
        OR (%2$L::boolean AND NULLIF(dt.%4$I, '') IS NOT NULL AND l.%6$I IS NULL)
    )$$,
        replace(p_step_code, '_location', '') || '_region_code_raw' = ANY (import.columns_whose_empty_cell_clears(v_job)),
        replace(p_step_code, '_location', '') || '_country_iso_2_raw' = ANY (import.columns_whose_empty_cell_clears(v_job)),
        replace(p_step_code, '_location', '') || '_region_code_raw',
        replace(p_step_code, '_location', '') || '_country_iso_2_raw',
        'resolved_' || replace(p_step_code, '_location', '') || '_region_id',
        'resolved_' || replace(p_step_code, '_location', '') || '_country_id',
        replace(p_step_code, '_location', '') || '_region_missing');
    v_unknown_cleared_code_json_sql := format($$jsonb_strip_nulls(jsonb_build_object(
        %3$L, CASE WHEN %1$L::boolean AND NULLIF(dt.%3$I, '') IS NOT NULL AND l.%5$I IS NULL AND NOT l.%7$I
                   THEN 'The region ''' || dt.%3$I || ''' is not a region in use. Fix the code, or leave the cell empty to clear the stored region (this job clears what a cell leaves empty, "Empty clears").' END,
        %4$L, CASE WHEN %2$L::boolean AND NULLIF(dt.%4$I, '') IS NOT NULL AND l.%6$I IS NULL
                   THEN 'The country ''' || dt.%4$I || ''' is not a country in use. Fix the code, or leave the cell empty to clear the stored country (this job clears what a cell leaves empty, "Empty clears").' END))$$,
        replace(p_step_code, '_location', '') || '_region_code_raw' = ANY (import.columns_whose_empty_cell_clears(v_job)),
        replace(p_step_code, '_location', '') || '_country_iso_2_raw' = ANY (import.columns_whose_empty_cell_clears(v_job)),
        replace(p_step_code, '_location', '') || '_region_code_raw',
        replace(p_step_code, '_location', '') || '_country_iso_2_raw',
        'resolved_' || replace(p_step_code, '_location', '') || '_region_id',
        'resolved_' || replace(p_step_code, '_location', '') || '_country_id',
        replace(p_step_code, '_location', '') || '_region_missing');

    -- Step 1: Materialize the batch data into a temp table for performance.
    -- The unit id of the job's mode finds the unit's stored location (import.location_row_sql).
    v_unit_id_column := CASE (v_job.definition_snapshot->'import_definition'->>'mode')
        WHEN 'legal_unit' THEN 'legal_unit_id' ELSE 'establishment_id' END;
    IF to_regclass('pg_temp.t_batch_data') IS NOT NULL THEN DROP TABLE t_batch_data; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_batch_data ON COMMIT DROP AS
        SELECT
            dt.row_id,
            dt.physical_region_code_raw, dt.physical_country_iso_2_raw,
            dt.postal_region_code_raw, dt.postal_country_iso_2_raw,
            dt.latitude_raw, dt.longitude_raw, dt.altitude_raw,
            dt.%3$I_address_part1_raw, dt.%3$I_address_part2_raw, dt.%3$I_address_part3_raw,
            dt.%3$I_postcode_raw, dt.%3$I_postplace_raw,
            dt.valid_from, dt.valid_until, dt.%2$I
        FROM %1$I dt
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip';
    $$, v_data_table_name /* %1$I */, v_unit_id_column /* %2$I */, v_prefix /* %3$I */);
    EXECUTE v_sql USING p_batch_seq;

    ANALYZE t_batch_data;

    -- Step 2: Resolve all distinct codes and numerics from the batch in separate temp tables.
    IF to_regclass('pg_temp.t_resolved_codes') IS NOT NULL THEN DROP TABLE t_resolved_codes; END IF;
    CREATE TEMP TABLE t_resolved_codes ON COMMIT DROP AS
    WITH distinct_codes AS (
        SELECT physical_region_code_raw AS code, 'region' AS type FROM t_batch_data WHERE NULLIF(physical_region_code_raw, '') IS NOT NULL
        UNION SELECT physical_country_iso_2_raw AS code, 'country' AS type FROM t_batch_data WHERE NULLIF(physical_country_iso_2_raw, '') IS NOT NULL
        UNION SELECT postal_region_code_raw AS code, 'region' AS type FROM t_batch_data WHERE NULLIF(postal_region_code_raw, '') IS NOT NULL
        UNION SELECT postal_country_iso_2_raw AS code, 'country' AS type FROM t_batch_data WHERE NULLIF(postal_country_iso_2_raw, '') IS NOT NULL
    )
    SELECT dc.code, dc.type, COALESCE(r.id, c.id) as resolved_id
    FROM distinct_codes dc
    LEFT JOIN public.region r ON dc.type = 'region' AND dc.code = r.code
    LEFT JOIN public.country c ON dc.type = 'country' AND dc.code = c.iso_2;

    IF to_regclass('pg_temp.t_resolved_numerics') IS NOT NULL THEN DROP TABLE t_resolved_numerics; END IF;
    CREATE TEMP TABLE t_resolved_numerics ON COMMIT DROP AS
    WITH distinct_numerics AS (
        SELECT latitude_raw AS num_string, 'NUMERIC(9,6)' AS num_type FROM t_batch_data WHERE NULLIF(latitude_raw, '') IS NOT NULL
        UNION SELECT longitude_raw AS num_string, 'NUMERIC(9,6)' AS num_type FROM t_batch_data WHERE NULLIF(longitude_raw, '') IS NOT NULL
        UNION SELECT altitude_raw AS num_string, 'NUMERIC(6,1)' AS num_type FROM t_batch_data WHERE NULLIF(altitude_raw, '') IS NOT NULL
    )
    SELECT
        dn.num_string, dn.num_type,
        cast_result.p_value, cast_result.p_error_message
    FROM distinct_numerics dn
    LEFT JOIN LATERAL import.try_cast_to_numeric_specific(dn.num_string, dn.num_type) AS cast_result ON TRUE;

    ANALYZE t_resolved_codes;
    ANALYZE t_resolved_numerics;

    v_sql := format($SQL$
        WITH
        lookups AS (
            SELECT
                bd.row_id AS data_row_id,
                -- Enhanced region resolution: always look for region by code, but validate context later
                (SELECT r.id FROM public.region r WHERE r.code = bd.physical_region_code_raw AND r.version_id = (SELECT region_version_id FROM public.settings LIMIT 1) AND r.kind <> 'missing'::public.region_kind) as resolved_physical_region_id,
                -- A code of kind missing (public.region_kind) is the list's marker for no region: it resolves to
                -- no region, is not an unknown code, and implies the domestic country as a region does.
                EXISTS (SELECT 1 FROM public.region r WHERE r.code = bd.physical_region_code_raw AND r.version_id = (SELECT region_version_id FROM public.settings LIMIT 1) AND r.kind = 'missing'::public.region_kind) as physical_region_missing,
                phys_c.resolved_id as resolved_physical_country_id,
                -- Enhanced region resolution: always look for region by code, but validate context later
                (SELECT r.id FROM public.region r WHERE r.code = bd.postal_region_code_raw AND r.version_id = (SELECT region_version_id FROM public.settings LIMIT 1) AND r.kind <> 'missing'::public.region_kind) as resolved_postal_region_id,
                -- A code of kind missing (public.region_kind) is the list's marker for no region: it resolves to
                -- no region, is not an unknown code, and implies the domestic country as a region does.
                EXISTS (SELECT 1 FROM public.region r WHERE r.code = bd.postal_region_code_raw AND r.version_id = (SELECT region_version_id FROM public.settings LIMIT 1) AND r.kind = 'missing'::public.region_kind) as postal_region_missing,
                post_c.resolved_id as resolved_postal_country_id,
                phys_lat.p_value as resolved_typed_latitude,
                phys_lat.p_error_message as latitude_error_msg,
                phys_lon.p_value as resolved_typed_longitude,
                phys_lon.p_error_message as longitude_error_msg,
                phys_alt.p_value as resolved_typed_altitude,
                phys_alt.p_error_message as altitude_error_msg,
                -- The location rules over the unit's stored location of this type (import.location_row_sql).
                (%20$s) AS country_emptied,
                (%21$s) AS region_abroad
            FROM t_batch_data bd
            LEFT JOIN LATERAL %22$s AS s ON true
            LEFT JOIN t_resolved_codes phys_c ON bd.physical_country_iso_2_raw = phys_c.code AND phys_c.type = 'country'
            LEFT JOIN t_resolved_codes post_c ON bd.postal_country_iso_2_raw = post_c.code AND post_c.type = 'country'
            LEFT JOIN t_resolved_numerics phys_lat ON bd.latitude_raw = phys_lat.num_string AND phys_lat.num_type = 'NUMERIC(9,6)'
            LEFT JOIN t_resolved_numerics phys_lon ON bd.longitude_raw = phys_lon.num_string AND phys_lon.num_type = 'NUMERIC(9,6)'
            LEFT JOIN t_resolved_numerics phys_alt ON bd.altitude_raw = phys_alt.num_string AND phys_alt.num_type = 'NUMERIC(6,1)'
        )
        UPDATE public.%1$I dt SET
            physical_address_part1 = NULLIF(dt.physical_address_part1_raw, ''),
            physical_address_part2 = NULLIF(dt.physical_address_part2_raw, ''),
            physical_address_part3 = NULLIF(dt.physical_address_part3_raw, ''),
            physical_postcode = NULLIF(dt.physical_postcode_raw, ''),
            physical_postplace = NULLIF(dt.physical_postplace_raw, ''),
            physical_region_id = l.resolved_physical_region_id,
            physical_country_id = %15$s,
            latitude = l.resolved_typed_latitude,
            longitude = l.resolved_typed_longitude,
            altitude = l.resolved_typed_altitude,
            postal_address_part1 = NULLIF(dt.postal_address_part1_raw, ''),
            postal_address_part2 = NULLIF(dt.postal_address_part2_raw, ''),
            postal_address_part3 = NULLIF(dt.postal_address_part3_raw, ''),
            postal_postcode = NULLIF(dt.postal_postcode_raw, ''),
            postal_postplace = NULLIF(dt.postal_postplace_raw, ''),
            postal_region_id = l.resolved_postal_region_id,
            postal_country_id = %16$s,
            action = CASE
                        WHEN (%6$s) OR (%10$s) OR (%18$s) THEN 'skip'::public.import_row_action_type -- Fatal error: set action to skip
                        ELSE dt.action -- Preserve existing action otherwise
                     END,
            state = CASE
                        WHEN (%6$s) OR (%10$s) OR (%18$s) THEN 'error'::public.import_data_state -- Fatal country error, any coordinate error, or an unknown code the job would clear
                        ELSE 'analysing'::public.import_data_state
                    END,
            errors = jsonb_strip_nulls(
                        (dt.errors - %3$L::text[]) -- Start with existing errors, clearing old ones for this step
                        || CASE WHEN (%6$s) THEN (%7$s) ELSE '{}'::jsonb END -- Add Fatal country/region error message
                        || (%11$s) -- Add Coordinate cast error messages
                        || (%12$s) -- Add Coordinate range error messages
                        || (%13$s) -- Add Postal coordinate present error message
                        || (%19$s) -- An unknown region or country code the job would clear
                    ),
            warnings = (
                        (dt.warnings - %8$L::text[]) -- Start with existing warnings, clearing old ones for this step
                        || CASE WHEN (%4$s) AND NOT ((%6$s) OR (%10$s) OR (%18$s)) THEN (%5$s) ELSE '{}'::jsonb END -- Add Non-fatal region/country codes (if no fatal/coord error)
                        || CASE WHEN (%10$s) THEN jsonb_strip_nulls(%14$s) ELSE '{}'::jsonb END -- Add Original invalid coordinate values (strip nulls here)
                    ),
            last_completed_priority = %9$L::INTEGER -- Always v_step.priority
        FROM lookups l
        WHERE dt.row_id = l.data_row_id;
    $SQL$,
        v_data_table_name,                          /* %1$I (target table) */
        v_default_country_id,                       /* %2$L (default country for region resolution) */
        v_error_keys_to_clear_arr,                  /* %3$L (for clearing error keys) */
        v_error_condition_sql,                      /* %4$s (non-fatal region/country error condition) */
        v_warnings_json_expr_sql,                   /* %5$s (for adding non-fatal region/country warnings) */
        v_fatal_error_condition_sql,                /* %6$s (fatal country/region error condition) */
        v_fatal_error_json_expr_sql,                /* %7$s (for adding fatal country/region error message) */
        v_warning_keys_to_clear_arr,                /* %8$L (for clearing warnings keys) */
        v_step.priority,                            /* %9$L (for last_completed_priority) */
        v_any_coord_error_condition_sql,            /* %10$s (any coordinate error condition) */
        v_coord_cast_error_json_expr_sql,           /* %11$s (coordinate cast error JSON) */
        v_coord_range_error_json_expr_sql,          /* %12$s (coordinate range error JSON) */
        v_postal_coord_present_error_json_expr_sql, /* %13$s (postal has coords error JSON) */
        v_coord_invalid_value_json_expr_sql,        /* %14$s (original invalid coordinate values JSON) */
        v_physical_country_id_expr,                 /* %15$s (physical_country_id with default fallback) */
        v_postal_country_id_expr,                   /* %16$s (postal_country_id with default fallback) */
        v_unit_id_column,                           /* %17$I (the unit id column of the job's mode) */
        v_unknown_cleared_code_sql,                 /* %18$s (an unknown code in a column the job clears) */
        v_unknown_cleared_code_json_sql,            /* %19$s (the error naming it) */
        v_rule->>'country_emptied',                 /* %20$s (an emptied country, values left) */
        v_rule->>'region_abroad',                   /* %21$s (a region for a location stored abroad) */
        COALESCE(v_rule->>'stored', '(SELECT NULL::integer AS id)') /* %22$s (the unit's stored location) */
    );

    RAISE DEBUG '[Job %] analyse_location: Single-pass batch update for non-skipped rows for step %: %', p_job_id, p_step_code, v_sql;

    BEGIN
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_location: Updated % non-skipped rows in single pass for step %.', p_job_id, v_update_count, p_step_code;

        -- Unconditionally advance priority for all rows in batch to ensure progress
        v_sql := format($$
            UPDATE public.%1$I dt SET
                last_completed_priority = %2$L
            WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L;
        $$, v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
        RAISE DEBUG '[Job %] analyse_location: Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_skipped_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_location: Advanced last_completed_priority for % total rows in batch for step %.', p_job_id, v_skipped_update_count, p_step_code;

        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name /* %1$I */, v_error_keys_to_clear_arr /* %2$L */);
        RAISE DEBUG '[Job %] analyse_location: Counting errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql
        INTO v_error_count
        USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_location: Estimated errors in this step for batch: %', p_job_id, v_error_count;

    EXCEPTION
        WHEN PROGRAM_LIMIT_EXCEEDED THEN -- e.g. statement too complex, or other similar limit errors
            error_message := SQLERRM;
            RAISE WARNING '[Job %] analyse_location: Program limit exceeded during single-pass batch update for step %: %. SQLSTATE: %', p_job_id, p_step_code, error_message, SQLSTATE;
            -- Fallback or simplified error marking might be needed here if the main query is too complex
            UPDATE public.import_job
            SET error = jsonb_build_object('analyse_location_error', format($$Program limit error for step %1$s: %2$s$$, p_step_code /* %1$s */, error_message /* %2$s */))::TEXT,
                state = 'failed'
            WHERE id = p_job_id;
            -- Don't re-throw - job is marked as failed
        WHEN OTHERS THEN
            error_message := SQLERRM;
            RAISE WARNING '[Job %] analyse_location: Unexpected error during single-pass batch update for step %: %. SQLSTATE: %', p_job_id, p_step_code, error_message, SQLSTATE;
            -- Attempt to mark individual data rows as error (best effort)
            BEGIN
                v_sql := format($$
                    UPDATE public.%1$I dt SET
                        state = %2$L,
                        errors = dt.errors || jsonb_build_object('location_batch_error', 'Unexpected error during update for step %3$s: ' || %4$L),
                        last_completed_priority = dt.last_completed_priority -- Do not advance priority on unexpected error, use existing LCP
                    WHERE dt.batch_seq = $1;
                $$, v_data_table_name /* %1$I */, 'error'::public.import_data_state /* %2$L */, p_step_code /* %3$s */, error_message /* %4$L */);
                RAISE DEBUG '[Job %] analyse_location: Marking rows as error in exception handler with SQL: %', p_job_id, v_sql;
                EXECUTE v_sql USING p_batch_seq;
            EXCEPTION WHEN OTHERS THEN
                RAISE WARNING '[Job %] analyse_location: Could not mark individual data rows as error after unexpected error: %', p_job_id, SQLERRM;
            END;
            -- Mark the job as failed
            UPDATE public.import_job
            SET error = jsonb_build_object('analyse_location_error', format($SQL$Unexpected error for step %1$s: %2$s$SQL$, p_step_code /* %1$s */, error_message /* %2$s */))::TEXT,
                state = 'failed'
            WHERE id = p_job_id;
            RAISE DEBUG '[Job %] analyse_location: Marked job as failed due to unexpected error for step %: %', p_job_id, p_step_code, error_message;
            -- Don't re-throw - job is marked as failed
    END;

    -- Propagate errors to all rows of a new entity if one fails (best-effort)
    BEGIN
        CALL import.propagate_fatal_error_to_entity_batch(p_job_id, v_data_table_name, p_batch_seq, v_error_keys_to_clear_arr, p_step_code);
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_location: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    RAISE DEBUG '[Job %] analyse_location (Batch): Finished analysis for batch for step %. Errors newly marked in this step: %', p_job_id, p_step_code, v_error_count;
END;
$procedure$
;

COMMIT;
