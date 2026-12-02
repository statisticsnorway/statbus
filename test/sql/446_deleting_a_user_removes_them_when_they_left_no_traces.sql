-- 5vkk2h: deleting a user removes the account when the user left no traces, else offers to deactivate.
--
-- public.user_delete(p_user_id) removes a user for good when no row in the register refers to them
-- (their own sessions, api keys and access grants go with them). A user who left traces (an edit,
-- an import job, an import definition, an image) is not removed: the call changes nothing and
-- returns one row per table naming how many rows refer to the user, so the admin page can say what
-- the user left and offer public.user_deactivate, the soft delete that blocks sign-in and keeps the
-- account the edits point to. The guards of test 098 (RLS, self, last admin) hold for both.

\i test/setup.sql

BEGIN;

CALL test.set_user_from_email('test.admin@statbus.org');
SELECT * FROM public.user_create(p_display_name => 'Test Traceless', p_email => 'test.traceless@statbus.org',
                                 p_statbus_role => 'regular_user'::statbus_role, p_password => 'Traceless#123!') \gset traceless_
SELECT * FROM public.user_create(p_display_name => 'Test Importer', p_email => 'test.importer@statbus.org',
                                 p_statbus_role => 'regular_user'::statbus_role, p_password => 'Importer#123!') \gset importer_

-- The traceless user signs in once, so they own a refresh session that goes with them.
SELECT (public.login('test.traceless@statbus.org', 'Traceless#123!')).error_code IS NULL AS traceless_signed_in;
SELECT count(*) > 0 AS traceless_has_session
  FROM auth.refresh_session WHERE user_id = (SELECT id FROM auth.user WHERE email = 'test.traceless@statbus.org');

-- The importer leaves a trace: an import job of their own.
INSERT INTO public.import_job (definition_id, slug, description, user_id, review, time_frame_ident)
SELECT d.id, 'import_446_trace', 'Test 446 trace', u.id, 'never', 'live'
  FROM public.import_definition AS d, auth.user AS u
 WHERE d.slug = 'legal_unit_job_provided' AND u.email = 'test.importer@statbus.org';

\echo "446.1 a user who left no traces is removed, with their sessions"
SELECT outcome, trace_table, trace_rows
  FROM public.user_delete((SELECT id FROM auth.user WHERE email = 'test.traceless@statbus.org'));
SELECT count(*) AS traceless_users_left FROM auth.user WHERE email = 'test.traceless@statbus.org';
SELECT count(*) AS traceless_sessions_left FROM auth.refresh_session AS s
 WHERE NOT EXISTS (SELECT 1 FROM auth.user AS u WHERE u.id = s.user_id);
SELECT count(*) AS traceless_login_role_left FROM pg_roles WHERE rolname = 'test.traceless@statbus.org';

\echo "446.2 a user who left traces is not removed: the call names what refers to them and changes nothing"
SELECT outcome, trace_table, trace_rows
  FROM public.user_delete((SELECT id FROM auth.user WHERE email = 'test.importer@statbus.org'))
 ORDER BY trace_table;
SELECT count(*) AS importer_users, bool_and(deleted_at IS NULL) AS importer_still_active
  FROM auth.user WHERE email = 'test.importer@statbus.org';

\echo "446.3 such a user is deactivated instead: deleted_at is set and sign-in is refused"
SELECT email, deleted_at IS NOT NULL AS deactivated
  FROM public.user_deactivate((SELECT id FROM auth.user WHERE email = 'test.importer@statbus.org'));
SELECT (public.login('test.importer@statbus.org', 'Importer#123!')).error_code AS importer_login;

\echo "446.4 a deactivated user who left no traces can still be removed"
SELECT * FROM public.user_create(p_display_name => 'Test Idle', p_email => 'test.idle@statbus.org',
                                 p_statbus_role => 'regular_user'::statbus_role, p_password => 'Idle#123!') \gset idle_
SELECT deleted_at IS NOT NULL AS deactivated
  FROM public.user_deactivate((SELECT id FROM auth.user WHERE email = 'test.idle@statbus.org'));
SELECT outcome FROM public.user_delete((SELECT id FROM auth.user WHERE email = 'test.idle@statbus.org'));
SELECT count(*) AS idle_users_left FROM auth.user WHERE email = 'test.idle@statbus.org';

\echo "446.5 an admin cannot delete themselves"
SAVEPOINT self_delete;
SELECT outcome FROM public.user_delete((SELECT id FROM auth.user WHERE email = 'test.admin@statbus.org'));
ROLLBACK TO SAVEPOINT self_delete;

ROLLBACK;
