-- Migration 20261219025807: release a region's units to no region before it becomes missing (8rjgej)
BEGIN;

-- The units whose locations name a region: those marking it missing would leave naming a marker
-- for no region, and those public.region_release_units moves.
CREATE FUNCTION public.region_unit_count(region public.region)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $region_unit_count$
    SELECT count(DISTINCT (l.legal_unit_id, l.establishment_id))::integer
      FROM public.location AS l
     WHERE l.region_id = region.id;
$region_unit_count$;
COMMENT ON FUNCTION public.region_unit_count(public.region) IS
  'The number of units (legal units and establishments) with a location, in any period, that names this region. A region can become kind missing only at 0 (admin.region_missing_is_unused); public.region_release_units brings it there. A computed field (region_unit_count), so the Regions upload can say how many units a row marking the region missing would move.';
GRANT EXECUTE ON FUNCTION public.region_unit_count(public.region) TO authenticated, regular_user, admin_user;

-- 8rjgej: the explicit step before a region in use becomes missing.
CREATE FUNCTION public.region_release_units(path public.ltree)
 RETURNS integer
 LANGUAGE plpgsql
AS $region_release_units$
DECLARE
    v_version_id integer;
    v_region public.region;
    v_units integer;
BEGIN
    -- The current region version, as the region upload finds it (admin.region_upload_upsert).
    SELECT s.region_version_id INTO v_version_id FROM public.settings AS s;
    IF v_version_id IS NULL THEN
        SELECT rv.id INTO v_version_id FROM public.region_version AS rv WHERE rv.enabled AND rv.lasts_to IS NULL;
    END IF;
    SELECT r.* INTO v_region FROM public.region AS r
     WHERE r.path = region_release_units.path AND r.version_id = v_version_id;
    IF v_region.id IS NULL THEN
        RAISE EXCEPTION 'No region % in the current region list', region_release_units.path
            USING ERRCODE = 'no_data_found';
    END IF;
    v_units := public.region_unit_count(v_region);
    -- Every period, as an import of the code for no region stores it: no region, the country kept
    -- (the domestic one the region set). The edit is the unit's history entry.
    UPDATE public.location AS l
       SET region_id = NULL,
           region_version_id = NULL,
           edit_comment = format('Region %s %s released to no region', v_region.code, v_region.name),
           edit_by_user_id = auth.uid(),
           edit_at = statement_timestamp()
     WHERE l.region_id = v_region.id;
    RETURN v_units;
END;
$region_release_units$;
COMMENT ON FUNCTION public.region_release_units(public.ltree) IS
  'Moves the units on a region of the current region list to no region: every location naming it, in every period, gets no region and keeps its country (the domestic one), as an import of the list''s code for no region stores it, with the edit comment "Region <code> <name> released to no region", who and when, which the unit''s history shows. Returns the number of units moved. A step of its own, run on purpose: a region in use becomes kind missing only after it (admin.region_missing_is_unused names it), so marking a code missing never moves units behind the user''s back. The Regions upload offers it, with the unit count, for a row marking a region in use missing. For administrators.';
REVOKE EXECUTE ON FUNCTION public.region_release_units(public.ltree) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.region_release_units(public.ltree) TO admin_user;

CREATE OR REPLACE FUNCTION admin.region_missing_is_unused()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_units integer := public.region_unit_count(OLD);
BEGIN
    IF v_units > 0 THEN
        -- OLD.code: a generated column is computed after BEFORE triggers.
        RAISE EXCEPTION 'Region % is used by % unit(s), so it can''t become missing (no region). Run public.region_release_units(''%'') first to move them to no region, or keep its kind',
            OLD.code, v_units, OLD.path
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$function$;
COMMENT ON FUNCTION admin.region_missing_is_unused() IS
  'Refuses a region becoming kind missing while units use it (public.region_unit_count), naming the count and public.region_release_units, the step that moves them to no region (admin.location_region_is_not_missing holds the other side).';

END;
