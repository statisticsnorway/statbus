---
id: 5vkk2h
title: "An admin can remove a user completely when the user has made no edits"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
An admin can remove a user who has written nothing to the register, deleting the account for good; a user with edits is deleted as today.

## Purpose
Owner 2026-12-02: 'Remove user completely (if no edits)'. Accounts made by mistake or for a test stay forever as deleted rows today, since public.user_delete only sets deleted_at.

## Principle
The database decides whether a user has edits: a user is removable only when no row references them outside what the user owns (sessions, api keys); one function removes, and refuses with the table name when the user has edits. Nothing is reassigned to make a removal possible.

## Details
public.user_delete(p_user_id) sets auth.user.deleted_at and revokes refresh sessions (STATBUS-309); app/src/app/admin/users/user-delete-action.tsx calls it. 22 foreign keys reference auth.user: edit_by_user_id on unit tables (ON DELETE RESTRICT), import_job.user_id, import_definition.user_id, image.uploaded_by_user_id; api_key, refresh_session and activity_category_access cascade. Admin page: a Remove action beside Delete, enabled only for a removable user, saying why when not.

## Depends on

## Acceptance
- [ ] A SQL test shows removing a user with no references deletes the auth.user row with its sessions and api keys, and removing a user with an edit_by_user_id reference is refused naming the table, leaving the user unchanged
- [ ] On the test slot in Chromium and Firefox, /admin/users offers Remove for a user with no edits and says why it is unavailable for one with edits; an e2e spec asserts both

## Notes
