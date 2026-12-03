---
id: mjt5de
title: "Review buttons wrap on a narrow screen"
state: "doing"
type: feature
priority: ""
assignee: ["ident-editor"]
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-03
updated: 2026-12-03
doing_since: "2026-12-03T10:16"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
---

## Goal
The job's Reject and two Approve buttons wrap onto a new line when the window is narrow instead of overflowing.

## Purpose
Owner review of rc.04 (2026-12-03): the review buttons with their row counts are long and do not wrap on a tighter screen.

## Principle
Buttons keep their full text and counts; the button row wraps (flex-wrap with a gap) in the job list and on the job page. No shortened labels.

## Details
Approve OK rows / Approve OK and warning rows / Reject on /import/jobs and /import/jobs/<job> (from migration 20261202192742 and its app change).

## Depends on

## Acceptance
- [ ] At 1024 and 1366 px wide, on a job waiting for review, all three buttons are fully visible on the job page and the job list, wrapping as needed, in Chromium and Firefox

## Notes


## History
- 2026-12-03T10:16 todo -> doing/active (take)
