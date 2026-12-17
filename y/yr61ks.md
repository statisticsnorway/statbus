---
id: yr61ks
title: "Import review buttons: one style for Reject, Cancel and Approve"
state: "doing"
type: feature
priority: ""
assignee: ["bonehound"]
labels: []
rank: "zzzzzzzzzzzw"
created: 2026-12-17
updated: 2026-12-17
doing_since: "2026-12-17T17:31"
stage: "active"
model: "claude-opus-4-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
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
- [ ] A proposal with before and after screenshots is shown to the owner
- [ ] The owner approves the buttons visually

## Notes


## History
- 2026-12-17T17:31 todo -> doing/active (take)
