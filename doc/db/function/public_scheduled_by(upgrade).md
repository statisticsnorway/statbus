```sql
CREATE OR REPLACE FUNCTION public.scheduled_by(u upgrade)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  SELECT CASE l.actor_source
           WHEN 'absent' THEN 'unknown'
           ELSE l.actor
         END
    FROM public.upgrade_state_log AS l
   WHERE l.upgrade_id = u.id
     AND l.new_state = 'scheduled'
     AND l.old_state IS DISTINCT FROM 'scheduled'
   ORDER BY l.logged_at DESC, l.id DESC
   LIMIT 1;
$function$
```
