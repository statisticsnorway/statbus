```sql
CREATE OR REPLACE FUNCTION public.region_unit_count(region region)
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
    SELECT count(DISTINCT (l.legal_unit_id, l.establishment_id))::integer
      FROM public.location AS l
     WHERE l.region_id = region.id;
$function$
```
