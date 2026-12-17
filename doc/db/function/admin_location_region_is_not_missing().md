```sql
CREATE OR REPLACE FUNCTION admin.location_region_is_not_missing()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    IF EXISTS (SELECT 1 FROM public.region AS r
                WHERE r.id = NEW.region_id AND r.kind = 'missing'::public.region_kind) THEN
        RAISE EXCEPTION 'Region % is the marker for no region (kind missing): store the location with no region instead',
            (SELECT r.code FROM public.region AS r WHERE r.id = NEW.region_id)
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$function$
```
