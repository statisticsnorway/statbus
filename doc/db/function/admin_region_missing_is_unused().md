```sql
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
$function$
```
