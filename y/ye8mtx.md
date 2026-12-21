---
id: ye8mtx
title: "k8s first start finishes after a stop between .git move and checkout"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzza"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
doing_since: "2026-12-21T13:52"
stage: "review"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","dove","hibiscus"]
review_by: "hibiscus"
review_since: "2026-12-21T13:53"
---

## Goal
An upgrader pod stopped mid first start reaches the same checkout at the site's commit as an uninterrupted first start.

## Purpose
owl's review 2026-12-21, tmp/k8s-review-findings.md finding 2: fresh is decided by .git being absent, so a pod killed after the rename and before checkout keeps an empty tree on the wrong HEAD for good.

## Principle
Decide by what must hold (HEAD at COMMIT_SHORT, tree checked out), not by .git's presence; red then green.

## Details
cli/statbus-upgrader/firststart.go:91-116,127. Read from code, not reproduced.

## Depends on

## Acceptance
- [x] firststart_test: a home with .git and no checkout ends at the same state as a fresh home (red before, green after)

## Notes


check 1: TestFirstStartAfterInterruptedCheckout: red HEAD on default branch (tmp/ye8mtx-red.log), green after fix (tmp/ye8mtx-green.log); package ok; commit ca3f277a8
## History
- 2026-12-21T13:52 todo -> doing/active (take)
- 2026-12-21T13:53 doing/active -> doing/review (review: dove ticked the last own check)
- 2026-12-21T13:53 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-21T18:25 handed to hibiscus: dove's session ended (closed 2026-12-21 14:00)
