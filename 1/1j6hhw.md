---
id: 1j6hhw
title: "Shipped rows are locked in the admin list editors"
state: "done"
type: feature
priority: ""
assignee: ["kikazaru"]
labels: []
group: ""
rank: "zzzzzzzzzzzr"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-03T11:18"
---

## Goal
In admin code-list editors a system row (custom = false) shows as System, its dialog locks all but Enabled, and custom rows can be deleted.

## Purpose
Owner review of rc.04 on /admin/unit-size: a system row's dialog let you type a new name, then Save failed with the guard's error; nothing said the row was a system row, and custom rows had no Delete.

## Principle
Show what is true before the user acts: lock what cannot change, don't let them fail. The database guard (admin.shipped_row_guard) stays the authority; the UI reads the same custom flag. Vocabulary is custom / system, never shipped. One shared treatment for every list page over a guarded table.

## Details
Pages: app/src/app/admin/{unit-size,data-sources,status} (the only admin editors over guarded tables). Owner decisions: (1) Custom column keeps its name; a system row shows a 'System' mark; dialog line 'System row: only Enabled can be changed'; guard messages reworded by a forward migration to 'system row (custom = false)'. (2) Custom rows get Delete in the dialog; system rows get none (disable instead); a custom row in use is refused in plain words with how many units use it, not the raw FK error.

## Depends on

## Acceptance
- [x] On /admin/unit-size, /admin/data-sources and /admin/status a shipped row is visibly marked in the list, its dialog has name and code locked with the line at the top, and toggling Enabled saves
- [x] A custom row's dialog edits name and code and saves; no shipped-row error can be reached from the UI; checked in Chromium and Firefox (screenshots)
- [x] A custom row's dialog has Delete (system rows have none); an unused custom row deletes; one in use is refused with the count of what uses it; checked in Chromium and Firefox
- [x] Guard messages say 'system row (custom = false)' (forward migration), test 447 expected output updated, ./dev.sh test fast green

## Notes


Owner 10:53: a custom row (e.g. unit size 'Mini' m) can't be deleted from the UI today; there is no Delete. Add Delete for custom rows only, in the same dialog; shipped rows offer no Delete (disable instead). A custom row in use by units cannot be deleted (FK): say so before or on Delete with how many units use it, in plain words, not the raw constraint error.
Owner 10:54: vocabulary is custom/system, not 'shipped' (system = custom false). UI: 'System' mark, dialog 'System row: only Enabled can be changed'. DB guard messages reworded in a forward migration: 'is a system row (custom = false)'.
check 1: 2e796ee5c: unit-size/data-sources/status lists show a locked 'System' badge in the Custom column; system dialog shows 'System row: only Enabled can be changed', name/code (and status priority/switches) read-only; Enabled off+on saved via enabled-only update in Chromium and Firefox (DB rows back to enabled=t). Shots: /Users/jhf/ssb/statbus_f/tmp/shots/{chromium,firefox}/*-1-list.png, *-2-system-dialog.png, *-3-system-disabled.png
check 2: 2e796ee5c: custom unit size name+code edited and saved (Tiny chromium / Tiny firefox); system rows have no Delete; custom 'Spare' deleted; custom 'Dormant' used by a legal unit refused with '“Dormant” cannot be deleted: it is used by 1 legal unit. Turn off Enabled to hide it instead.' Migration 20261203105600 rewords guard to 'system row (custom = false)'; ./dev.sh test fast 148/148, 447+451 pass; tsc/lint/jest 770 green. Shots: /Users/jhf/ssb/statbus_f/tmp/shots/{chromium,firefox}/unit-size-4/5, status-4/5(/6 chromium)
In-use counts are rows of each referencing table (a unit with several periods counts once per period); exact enough for the message. Data-source references that ON DELETE SET NULL (activity, location, stat_for_unit) do not block delete and are not counted.
landed 2e796ee on master 2026-12-03: admin: system rows locked to Enabled, custom rows deletable, guard says system…
check 3: 2e796ee5c: Chromium+Firefox: system dialogs hasDelete=0; custom 'Spare (unused)' deleted (0 rows after); custom 'Dormant' used by 1 legal unit refused: '“Dormant” cannot be deleted: it is used by 1 legal unit. Turn off Enabled to hide it instead.' Shots /Users/jhf/ssb/statbus_f/tmp/shots/*/status-4-confirm-delete.png, status-5-in-use-refused.png, chromium/status-6-after-delete.png
check 4: 2e796ee5c: migration 20261203105600 (up/down from \sf); 447 expected now 'unit_size row <id> is a system row (custom = false): only enabled can change, not name'; ./dev.sh test fast: All 148 passed (tmp/test-fast.log in statbus_f); doc/db regenerated, no deletions
Reflection (open, 2026-12-03, kikazaru): The task said 'shipped' throughout while the owner's vocabulary turned out to be custom/system, and setting up a fresh worktree slot had no written recipe (copying .env.config from another slot carried its POSTGRES_APP_DB and SITE_DOMAIN, which collided).
check 3: b5f513736: count is now distinct units via public.code_list_row_usage; a 3-period legal unit shows '“Dormant” cannot be deleted: it is used by 1 legal unit.' in Chromium+Firefox (/Users/jhf/ssb/statbus_f/tmp/shots/{chromium,firefox}/status-5-in-use-refused.png); test 463 (3 rows, 1 unit) + jest code-list-usage.test.ts; fast suite 148/148
landed b5f5137 on master 2026-12-03: admin: a code-list row in use counts units, not their periods (1j6hhw)
## History
- 2026-12-03T10:52 todo -> doing/active (take)
- 2026-12-03T11:16 doing/active -> doing/review (review: kikazaru ticked the last own check)
- 2026-12-03T11:16 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-03T11:18 doing/review -> done (done); was doing_since: 2026-12-03T10:52; review_by: rabbit; review_since: 2026-12-03T11:16
