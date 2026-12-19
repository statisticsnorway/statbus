```sql
CREATE OR REPLACE FUNCTION public.region_release_units(path ltree)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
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
$function$
```
