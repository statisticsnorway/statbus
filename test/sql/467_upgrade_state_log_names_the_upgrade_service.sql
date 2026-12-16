BEGIN;
\i test/setup.sql

\echo "Test 467: a change the upgrade service makes on its own is recorded as upgrade-service (13jcq7)."
\echo "The service names its connections statbus-upgrade-daemon-<pid>; an operator's name still wins,"
\echo "and another program without a name stays absent."

INSERT INTO public.upgrade (commit_sha, commit_version, state, discovered_at, committed_at, summary)
VALUES ('4674674674674674674674674674674674674644', 'v0.0.0-test467', 'available', now(), now(), 'Test 467')
RETURNING id \gset test_

SET LOCAL application_name = 'statbus-upgrade-daemon-4242';
UPDATE public.upgrade SET state = 'scheduled', scheduled_at = now() WHERE id = :test_id;
\echo "1 the service on its own:"
SELECT old_state, new_state, actor, actor_source FROM public.upgrade_state_log WHERE upgrade_id = :test_id ORDER BY id DESC LIMIT 1;

SELECT set_config('statbus.actor', 'test-operator', true) \gset
UPDATE public.upgrade SET state = 'skipped', skipped_at = now() WHERE id = :test_id;
\echo "2 the service acting for an operator:"
SELECT old_state, new_state, actor, actor_source FROM public.upgrade_state_log WHERE upgrade_id = :test_id ORDER BY id DESC LIMIT 1;

SELECT set_config('statbus.actor', '', true) \gset
SET LOCAL application_name = 'psql';
INSERT INTO public.upgrade (commit_sha, commit_version, state, discovered_at, committed_at, summary)
VALUES ('4674674674674674674674674674674674674645', 'v0.0.1-test467', 'available', now(), now(), 'Test 467 b')
RETURNING id \gset other_
UPDATE public.upgrade SET state = 'scheduled', scheduled_at = now() WHERE id = :other_id;
\echo "3 another program without a name:"
SELECT old_state, new_state, actor, actor_source FROM public.upgrade_state_log WHERE upgrade_id = :other_id ORDER BY id DESC LIMIT 1;

\echo "4 public.completed_by names who completed an upgrade; NULL before it completes:"
SELECT public.completed_by(u) IS NULL AS not_completed_yet FROM public.upgrade AS u WHERE id = :other_id;
SELECT set_config('statbus.actor', './sb install', true) \gset
UPDATE public.upgrade SET state = 'completed', completed_at = now(), log_relative_file_path = 'test467.log' WHERE id = :other_id;
SELECT public.completed_by(u) AS completed_by FROM public.upgrade AS u WHERE id = :other_id;

SELECT set_config('statbus.actor', '', true) \gset
SET LOCAL application_name = 'statbus-upgrade-daemon-4242';
INSERT INTO public.upgrade (commit_sha, commit_version, state, discovered_at, committed_at, summary, scheduled_at)
VALUES ('4674674674674674674674674674674674674646', 'v0.0.2-test467', 'scheduled', now(), now(), 'Test 467 c', now())
RETURNING id \gset third_
UPDATE public.upgrade SET state = 'completed', completed_at = now(), log_relative_file_path = 'test467.log' WHERE id = :third_id;
SELECT public.completed_by(u) AS completed_by FROM public.upgrade AS u WHERE id = :third_id;

\echo "5 ./sb upgrade apply names itself in statbus.program on the shared connection name (shnvkb):"
INSERT INTO public.upgrade (commit_sha, commit_version, state, discovered_at, committed_at, summary)
VALUES ('4674674674674674674674674674674674674647', 'v0.0.3-test467', 'available', now(), now(), 'Test 467 d')
RETURNING id \gset fourth_
SELECT set_config('statbus.program', './sb upgrade apply', true) \gset
UPDATE public.upgrade SET state = 'scheduled', scheduled_at = now() WHERE id = :fourth_id;
SELECT old_state, new_state, actor, actor_source FROM public.upgrade_state_log WHERE upgrade_id = :fourth_id ORDER BY id DESC LIMIT 1;
SELECT public.scheduled_by(u) AS scheduled_by FROM public.upgrade AS u WHERE id = :fourth_id;
\echo "6 a program's own name is a record, not an operator: the guard that rescheduling a dismissed or failed upgrade reads stays false:"
SELECT public.upgrade_transition_actor_present() AS operator_present;
SELECT set_config('statbus.actor', 'test-operator', true) \gset
UPDATE public.upgrade SET state = 'skipped', skipped_at = now() WHERE id = :fourth_id;
\echo "7 an operator's name wins over the program's:"
SELECT old_state, new_state, actor, actor_source FROM public.upgrade_state_log WHERE upgrade_id = :fourth_id ORDER BY id DESC LIMIT 1;

ROLLBACK;
