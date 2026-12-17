```sql
CREATE OR REPLACE FUNCTION admin.region_missing_is_unused()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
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
$function$
```
