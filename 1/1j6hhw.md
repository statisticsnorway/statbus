---
id: 1j6hhw
title: "Shipped rows are locked in the admin list editors"
state: "doing"
type: feature
priority: ""
assignee: ["kikazaru"]
labels: []
group: ""
rank: "zzzzzzzzzzzt"
created: 2026-12-03
updated: 2026-12-03
doing_since: "2026-12-03T10:52"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
---

## Goal
In admin code-list editors a shipped row shows as shipped in the list, and its dialog locks name and code, leaving only Enabled to change.

## Purpose
Owner review of rc.04 on /admin/unit-size: a shipped row's dialog lets you type a new name, then Save fails with 'unit_size row 2 is shipped with StatBus: only enabled can change, not name'. Nothing in the list or dialog says the row is shipped.

## Principle
Show what is true before the user acts: lock what cannot change, don't let them fail. The database guard (admin.shipped_row_guard) stays the authority; the UI reads the same custom flag. One shared treatment for every list page with shipped rows.

## Details
Pages: app/src/app/admin/{unit-size,data-sources,status}/page.tsx (+ update-*.ts), and any other admin page over a guarded table (migration 20261202134447: activity_category, sector, legal_form, status, unit_size, region_version, country, ..., data_source). List today has a Custom ✓/✗ column. Dialog: name and code read-only with a short line ('Shipped with StatBus: only Enabled can be changed') at the top; list: a visual mark on shipped rows (e.g. 'Shipped' badge or lock). Custom rows edit as before.

## Depends on

## Acceptance
- [x] On /admin/unit-size, /admin/data-sources and /admin/status a shipped row is visibly marked in the list, its dialog has name and code locked with the line at the top, and toggling Enabled saves
- [ ] A custom row's dialog edits name and code and saves; no shipped-row error can be reached from the UI; checked in Chromium and Firefox (screenshots)

## Notes


Owner 10:53: a custom row (e.g. unit size 'Mini' m) can't be deleted from the UI today; there is no Delete. Add Delete for custom rows only, in the same dialog; shipped rows offer no Delete (disable instead). A custom row in use by units cannot be deleted (FK): say so before or on Delete with how many units use it, in plain words, not the raw constraint error.
Owner 10:54: vocabulary is custom/system, not 'shipped' (system = custom false). UI: 'System' mark, dialog 'System row: only Enabled can be changed'. DB guard messages reworded in a forward migration: 'is a system row (custom = false)'.
check 1: 2e796ee5c: unit-size/data-sources/status lists show a locked 'System' badge in the Custom column; system dialog shows 'System row: only Enabled can be changed', name/code (and status priority/switches) read-only; Enabled off+on saved via enabled-only update in Chromium and Firefox (DB rows back to enabled=t). Shots: /Users/jhf/ssb/statbus_f/tmp/shots/{chromium,firefox}/*-1-list.png, *-2-system-dialog.png, *-3-system-disabled.png
## History
- 2026-12-03T10:52 todo -> doing/active (take)
