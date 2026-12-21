---
id: ye8mtx
title: "k8s first start finishes after a stop between .git move and checkout"
state: "doing"
type: feature
priority: ""
assignee: ["dove"]
labels: []
rank: "zzzzzzzzzzzu"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
doing_since: "2026-12-21T13:52"
stage: "active"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","dove"]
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
- [ ] firststart_test: a home with .git and no checkout ends at the same state as a fresh home (red before, green after)

## Notes


## History
- 2026-12-21T13:52 todo -> doing/active (take)
