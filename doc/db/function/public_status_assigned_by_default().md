```sql
CREATE OR REPLACE FUNCTION public.status_assigned_by_default()
 RETURNS integer
 LANGUAGE sql
 STABLE
AS $function$
    SELECT s.id FROM public.status AS s WHERE s.assigned_by_default AND s.enabled;
$function$
```
