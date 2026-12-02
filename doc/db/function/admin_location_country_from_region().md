```sql
CREATE OR REPLACE FUNCTION admin.location_country_from_region()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    NEW.country_id := (SELECT s.country_id FROM public.settings AS s LIMIT 1);
    RETURN NEW;
END;
$function$
```
