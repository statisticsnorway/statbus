---
id: qat9qb
title: "sb upgrade dismiss fails on a scheduled row (chk_upgrade_state_attributes)"
state: todo
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-03
updated: 2026-12-03
---

## Goal
sb upgrade dismiss <target> works on a row in state scheduled, as it does on an available row

## Purpose
An operator who scheduled a version and changes their mind cannot dismiss it from the CLI; the command fails with a database error

## Principle
Fix the server path on master; the row ends in a state the constraint allows; no change to rows in other states

## Details
Seen 2026-12-03 on both Kubernetes test sites (feat/k8s-prototype at eab09ee6c, sb upgrade service in the upgrader pod), same code as a server: kubectl exec deploy/upgrader -- sb upgrade dismiss d8e29ff0ca00736f27a6f48fdd58c630e2b59002 on a row with state=scheduled, scheduled_at set: 'Error: dismiss v2026.12.2-rc.01-219-gd8e29ff0c: ERROR: new row for relation "upgrade" violates check constraint "chk_upgrade_state_attributes" (SQLSTATE 23514)'. Likely dismiss sets state dismissed without clearing scheduled_at. Journal: statbus_c tmp/journal.md 02:38. Workaround in test/k8s: unschedule as the admin UI does (state available, scheduled_at null).

## Depends on

## Acceptance
- [ ] A test dismisses a scheduled row with sb upgrade dismiss and the command succeeds
- [ ] Dismissing a scheduled row first leaves it as the admin UI's unschedule does (state available, scheduled_at null), then dismissed; the constraint holds

## Notes
