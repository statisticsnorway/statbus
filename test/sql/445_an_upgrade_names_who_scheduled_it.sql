-- test-isolation: database-per-test
\i test/setup.sql

-- 68sey5: an upgrade names who scheduled it (public.scheduled_by, the PostgREST computed column the
-- upgrades page reads). Scheduling is public.upgrade_schedule, as Upgrade Now on the page and
-- ./sb upgrade schedule call it; public.upgrade_state_log records the actor of its change into
-- scheduled. Each scenario commits, as those callers do; the row is deleted at the end.

BEGIN;
INSERT INTO public.upgrade (commit_sha, commit_version, state, discovered_at, committed_at, summary)
VALUES ('6868686868686868686868686868686868686868', 'v0.0.0-68sey5', 'available', now(), now(),
        'Test 445 row, deleted at the end of this file')
RETURNING id \gset test_
COMMIT;

\echo -- Never scheduled: no one is named.
SELECT public.scheduled_by(u) FROM public.upgrade AS u WHERE u.id = :test_id;

\echo -- An admin signed in schedules it (Upgrade Now on the upgrades page): their email.
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT schedule_result FROM public.upgrade_schedule(p_commit_sha => '6868686868686868686868686868686868686868');
COMMIT;
RESET ROLE;
SELECT public.scheduled_by(u) FROM public.upgrade AS u WHERE u.id = :test_id;

\echo -- The upgrade starts: still the admin who scheduled it.
UPDATE public.upgrade SET state = 'in_progress', started_at = now() WHERE id = :test_id;
SELECT public.scheduled_by(u) FROM public.upgrade AS u WHERE u.id = :test_id;

\echo -- It fails and an operator of ./sb schedules it again: the latest scheduling names that operator.
UPDATE public.upgrade SET state = 'failed', error = 'test 445 failure' WHERE id = :test_id;
BEGIN;
SELECT set_config('statbus.actor', 'operator-445', true) IS NOT NULL AS actor_set;
SELECT schedule_result FROM public.upgrade_schedule(p_commit_sha => '6868686868686868686868686868686868686868');
COMMIT;
SELECT public.scheduled_by(u) FROM public.upgrade AS u WHERE u.id = :test_id;

DELETE FROM public.upgrade_state_log WHERE upgrade_id = :test_id;
DELETE FROM public.upgrade WHERE id = :test_id;
