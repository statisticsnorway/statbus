---
id: 5vkk2h
title: "Deleting a user removes them when they left no traces, else offers to deactivate"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzvc"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T11:27"
---

## Goal
Delete on a user removes the account for good when nothing in the register points to it, and otherwise offers Deactivate.

## Purpose
Accounts made by mistake or for a test stay forever as deleted rows today, since public.user_delete only sets deleted_at; the owner wants them gone (2026-12-02), and no anonymising, since a row kept for accountability without knowing who serves no purpose (09:52).

## Principle
One Delete, decided by the database: a user with no row referencing them, other than their own sessions, api keys and activity category access (which cascade), is removed for good; anyone else is refused with what references them, and Deactivate (today's soft delete) is offered. Nothing is reassigned or anonymised.

## Details
Today: public.user_delete(p_user_id) sets auth.user.deleted_at and revokes refresh sessions (STATBUS-309); app/src/app/admin/users/user-delete-action.tsx calls it. Foreign keys to auth.user (22): edit_by_user_id on the unit and detail tables, ON DELETE RESTRICT (traces); import_job.user_id and import_definition.user_id, ON DELETE NO ACTION (traces); image.uploaded_by_user_id, ON DELETE NO ACTION per confdeltype 'a' (a trace); api_key, refresh_session, activity_category_access, ON DELETE CASCADE (go with the user). Design: public.user_delete removes a traceless user, and otherwise returns the traces (table and count) and changes nothing; public.user_deactivate does what user_delete does today. Admin page: Delete; when there are traces, a dialog lists them and offers Deactivate.

## Depends on

## Acceptance
- [x] A SQL test shows public.user_delete removes a user with no traces (the auth.user row, its refresh session and its login role gone), and for a user with an import_job trace returns that table and count and leaves the user unchanged; public.user_deactivate then sets deleted_at and revokes the sessions
- [x] On the test slot in Chromium and Firefox, Delete on /admin/users removes a user with no traces, and for a user with traces shows what they left and deactivates on Deactivate; an e2e spec asserts both

## Notes

Owner 10:31 on force delete: not built. Editing rows require a user (edit_by_user_id NOT NULL, ON DELETE RESTRICT on 15 tables), so a forced removal would have to hand the user's edits to someone else or delete them; if it is ever truly needed, anonymise the deactivated account by hand instead (clear its name and email, keep the row the edits point to). The app offers Delete (no traces) or Deactivate (traces) only.


check 1: b7e03e38d, test/sql/446_deleting_a_user_removes_them_when_they_left_no_traces.sql: a traceless user is removed by public.user_delete (outcome deleted; the auth.user row, its refresh session and its login role gone); a user with an import job gets outcome has_traces with import_job 1 and stays active; public.user_deactivate sets deleted_at and login returns USER_DELETED. Red before the migration (column outcome does not exist, tmp/5vkk2h/red-446.out), green after; fast suite 151/151.
check 2: b7e03e38d, app/tests/e2e/admin-users-delete.spec.ts on :3031: Delete on a traceless user shows 'left nothing in the register' and removes the account; for a user with an import job the dialog says 'import_job (1)' and Deactivate sets deleted_at. Red on the old page (dialog not found), green in Chromium and Firefox; the spec deletes its users afterwards.
landed b7e03e3 on master 2026-12-02: db, app: deleting a user removes them when they left no traces, else they can be…
rabbit reviewed b7e03e38d (11:03): correct as is. The user id columns without a foreign key are derived (statistical_unit, timeline_*.last_edit_by_user_id) or import_job_N_data rows, whose source rows are keyed and so counted; a trace written between the check and the delete is still stopped by the RESTRICT/NO ACTION keys.
CI green on b7e03e38d: Fast Tests (incl. import speed job), Go Test, Images, app build & lint, Harness Selftest.
## History
- 2026-12-02T10:32 todo -> doing/active (take)
- 2026-12-02T10:54 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-02T10:54 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T10:56 answered review, by rabbit, for hibiscus (doing/review -> doing/active):
  > review by rabbit
  looks right. Read b7e03e38d: user_traces reads every non-cascading FK to auth.user from the catalog, user_delete deletes only when it finds none, and a trace written between the check and the delete is still stopped by the RESTRICT/NO ACTION keys, which the page handles. The user id columns without a key are derived tables (statistical_unit, timeline_*.last_edit_by_user_id) and import_job_N_data rows. Their source rows are keyed (the units' edit_by_user_id, import_job.user_id), so a user with such rows already has a counted trace. Nothing to change.
- 2026-12-02T10:56 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1)
- 2026-12-02T11:03 hibiscus read the answer: hug task note 5vkk2h "rabbit reviewed b7e03e38d (11:03): correct as is. The user id columns without a foreign key are derived (statistical_un…"
- 2026-12-02T11:03 outcome 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T11:03 answer 1 acknowledged by hibiscus
- 2026-12-02T11:07 outcome 1 acknowledged by rabbit
- 2026-12-02T11:27 doing/active -> done (done); was doing_since: 2026-12-02T10:32
