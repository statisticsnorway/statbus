---
id: 5vkk2h
title: "Deleting a user removes them when they left no traces, else offers to deactivate"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-02
updated: 2026-12-02
doing_since: "2026-12-02T10:32"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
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
- [ ] A SQL test shows public.user_delete removes a user with no traces (the auth.user row with its sessions and api keys gone), and for a user with an edit_by_user_id trace returns that table and count and leaves the user unchanged; public.user_deactivate then sets deleted_at and revokes the sessions
- [ ] On the test slot in Chromium and Firefox, Delete on /admin/users removes a user with no traces, and for a user with traces shows what they left and deactivates on Deactivate; an e2e spec asserts both

## Notes

Owner 10:31 on force delete: not built. Editing rows require a user (edit_by_user_id NOT NULL, ON DELETE RESTRICT on 15 tables), so a forced removal would have to hand the user's edits to someone else or delete them; if it is ever truly needed, anonymise the deactivated account by hand instead (clear its name and email, keep the row the edits point to). The app offers Delete (no traces) or Deactivate (traces) only.


## History
- 2026-12-02T10:32 todo -> doing/active (take)
