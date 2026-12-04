```sql
CREATE OR REPLACE FUNCTION public.location_country_by_default()
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
    SELECT s.country_id FROM public.settings AS s WHERE s.only_one_setting;
$function$
```
