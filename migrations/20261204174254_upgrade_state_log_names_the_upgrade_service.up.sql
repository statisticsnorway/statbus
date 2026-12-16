-- Migration 20261204174254: upgrade state log names the upgrade service
--
-- A change the upgrade service makes on its own (no signed-in user, no operator
-- name in statbus.actor) recorded actor_source absent, so /admin/upgrades showed
-- no one (13jcq7). The service's connections carry application_name
-- statbus-upgrade-daemon-<pid>; the capture trigger records such a change as
-- upgrade-service, self-reported, unless the change names its program in
-- statbus.program, as a one-shot ./sb upgrade apply does (shnvkb).
-- Rows already written keep what they recorded.
-- public.completed_by names who completed an upgrade, as scheduled_by names who scheduled it.
BEGIN;

CREATE OR REPLACE FUNCTION public.upgrade_state_log_capture()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid integer;
  v_actor text;
  v_actor_source public.upgrade_actor_source;
BEGIN
  -- STATBUS-317: precedence order, recorded as value + how it is known.
  v_uid := auth.uid();
  IF v_uid IS NOT NULL THEN
    SELECT email INTO v_actor FROM auth."user" WHERE id = v_uid;
    v_actor_source := 'verified';
  ELSE
    -- STATBUS-317 TRAP #2 (architect): set_config(..., true) is
    -- transaction-local. A caller that writes in autocommit (two separate
    -- statements, no explicit BEGIN) would have this setting evaporate
    -- before this trigger ever fires, and every row would silently record
    -- 'absent' -- a feature that appears built and records nothing. The
    -- CLI side of this contract (cli/internal/upgrade) wraps SET-then-write
    -- in one transaction; this trigger just reads whatever survived.
    v_actor := NULLIF(current_setting('statbus.actor', true), '');
    -- 13jcq7: the upgrade service names its connections
    -- statbus-upgrade-daemon-<pid> (cli/internal/upgrade recoveryDSN); a change
    -- it makes without an operator's name is its own, recorded as
    -- upgrade-service. Only the record changes: the transition guards read
    -- public.upgrade_transition_actor_present(), which does not look at this.
    -- shnvkb: a one-shot ./sb upgrade verb (apply, schedule, dismiss) shares the
    -- service's connection name and names itself in statbus.program, which only
    -- the record reads: a program's name is no operator for the transition guards.
    v_actor := COALESCE(v_actor, NULLIF(current_setting('statbus.program', true), ''));
    IF v_actor IS NULL
       AND current_setting('application_name', true) LIKE 'statbus-upgrade-daemon-%' THEN
      v_actor := 'upgrade-service';
    END IF;
    IF v_actor IS NOT NULL THEN
      v_actor_source := 'self-reported';
    ELSE
      v_actor_source := 'absent';
    END IF;
  END IF;

  INSERT INTO public.upgrade_state_log (
    upgrade_id, old_state, new_state, old_parked_at, new_parked_at,
    application_name, query, backend_pid, logged_at, actor, actor_source,
    old_error, old_log_relative_file_path, old_backup_path,
    old_recovery_parked_reason, old_recovery_attempts,
    old_rollback_finish_pending_at, new_rollback_finish_pending_at)
  VALUES (
    NEW.id, OLD.state, NEW.state, OLD.recovery_parked_at, NEW.recovery_parked_at,
    current_setting('application_name', true), current_query(),
    pg_backend_pid(), clock_timestamp(), v_actor, v_actor_source,
    OLD.error, OLD.log_relative_file_path, OLD.backup_path,
    OLD.recovery_parked_reason, OLD.recovery_attempts,
    OLD.rollback_finish_pending_at, NEW.rollback_finish_pending_at);
  RETURN NEW;
END;
$function$;

-- Who completed an upgrade, beside who scheduled it: an upgrade that was installed
-- (./sb install completing a discovered version, dev's deploy) or run by the service
-- without being scheduled has no scheduler, and /admin/upgrades showed no one (13jcq7).
CREATE FUNCTION public.completed_by(u public.upgrade)
RETURNS text
LANGUAGE sql
STABLE
AS $completed_by$
  SELECT CASE l.actor_source
           WHEN 'absent' THEN 'unknown'
           ELSE l.actor
         END
    FROM public.upgrade_state_log AS l
   WHERE l.upgrade_id = u.id
     AND l.new_state = 'completed'
     AND l.old_state IS DISTINCT FROM 'completed'
   ORDER BY l.logged_at DESC, l.id DESC
   LIMIT 1;
$completed_by$;

COMMENT ON FUNCTION public.completed_by(public.upgrade) IS
  'Who completed this upgrade, as public.upgrade_state_log recorded it on the change into completed: the signed-in user''s email (verified), or the name the program gave itself such as ./sb install or upgrade-service (self-reported), or unknown when the change carried no actor. NULL when the upgrade never completed. A PostgREST computed column: select=*,completed_by.';

END;
