---
id: yr61ks
title: "Import review buttons: one style for Reject, Cancel and Approve"
state: "done"
type: feature
priority: ""
assignee: ["bonehound"]
labels: []
rank: "zzzzzzzzzzxg"
created: 2026-12-17
updated: 2026-12-17
model: "claude-opus-4-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-17T17:45"
---

## Goal
The import data page's Reject, Cancel import and Approve buttons share one style rule the owner approves visually.

## Purpose
Owner's screenshot review 2026-12-17: Reject and Cancel import are outlined while Approve OK rows (green) and Approve OK and warning rows (orange) are filled, which reads as two different kinds of control.

## Principle
One rule for action buttons across the import pages, decided once and applied everywhere; the owner reviews screenshots before it is done.

## Details
Buttons: app/src/components/import/ApproveRows.tsx (Reject, Approve OK rows (n), Approve OK and warning rows (n)) and app/src/app/import/jobs/[jobSlug]/data/page.tsx (Cancel import, with the target icon). Also see app/src/app/import/jobs/page.tsx. Propose the rule (for example: filled for the action that moves the job forward, outlined for actions that end it) with before/after screenshots.

## Depends on

## Acceptance
- [x] A proposal with before and after screenshots is shown to the owner
- [x] The owner approves the buttons visually

## Notes


check 1: Branch feat/yr61ks-review-buttons; before/after shots in statbus_a/tmp/yr61ks/shots; live at https://a.statbus.org:3041/import/jobs/import_job_yr61ks/data
check 2: Owner approved 2026-12-17 22:44 via hibiscus: "the action buttons are consistent now - let's go with this". Shots: statbus_a/tmp/yr61ks/shots/. Merged to master as aa41c25ff.
landed aa41c25 on master 2026-12-17: app: import review buttons share one style, filled in the colour of their…
## History
- 2026-12-17T17:31 todo -> doing/active (take)
- 2026-12-17T17:34 doing/active -> doing/review (review: bonehound ticked the last own check)
- 2026-12-17T17:34 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_test
- 2026-12-17T17:45 doing/review -> done (done); was doing_since: 2026-12-17T17:31; review_by: rabbit; review_since: 2026-12-17T17:34
