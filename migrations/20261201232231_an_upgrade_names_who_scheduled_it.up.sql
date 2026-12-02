BEGIN;

-- 68sey5: an upgrade names who scheduled it. public.upgrade_state_log records every state change
-- with its actor (upgrade_state_log_capture: the signed-in user's email, else the self-reported
-- statbus.actor, else absent); scheduling is the change into 'scheduled', made by
-- public.upgrade_schedule. The upgrade row keeps only when (scheduled_at), so this computed column
-- reads who from the log entry of the latest scheduling.
CREATE FUNCTION public.scheduled_by(u public.upgrade)
RETURNS text
LANGUAGE sql
STABLE
AS $scheduled_by$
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
$scheduled_by$;

COMMENT ON FUNCTION public.scheduled_by(public.upgrade) IS
  'Who scheduled this upgrade most recently, as public.upgrade_state_log recorded it on the change into scheduled: the signed-in user''s email (verified), or the name the scheduling program gave itself such as an operator of ./sb or upgrade-service (self-reported), or unknown when the change carried no actor. NULL when the upgrade was never scheduled. A PostgREST computed column: select=*,scheduled_by.';

END;
