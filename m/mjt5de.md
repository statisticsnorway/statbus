---
id: mjt5de
title: "Review buttons wrap on a narrow screen"
state: "done"
type: feature
priority: ""
assignee: ["ident-editor"]
labels: []
group: ""
rank: "zzzzzzzzzzzv"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-03T10:22"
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
- [x] At 1024 and 1366 px wide, on a job waiting for review, all three buttons are fully visible on the job page and the job list, wrapping as needed, in Chromium and Firefox

## Notes


check 1: e39fba9c2: job page review bar is flex-wrap; at 1024 and 1366 all three fit on one line, at 768 'Approve OK and warning rows (12,987)' wraps to a second line with full label (before: label squeezed to 5 lines). Job list offers them in the row menu, one per line, fully inside the viewport at 768/1024/1366. Chromium and Firefox; job 47 faked as waiting_for_review in REST responses only. /Users/jhf/ssb/statbus_d/tmp/mjt5de-{before,after}-{chromium,firefox}-{768,1024,1366}-{job,list}.png; tsc/lint/test 770 pass
landed e39fba9 on master 2026-12-03: app: review bar buttons wrap on a narrow window (mjt5de)
## History
- 2026-12-03T10:16 todo -> doing/active (take)
- 2026-12-03T10:22 doing/active -> done (done); was doing_since: 2026-12-03T10:16
