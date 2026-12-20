---
id: pbemqb
title: "Two install-recovery self-tests fail on a developer Mac"
state: "doing"
type: feature
priority: ""
assignee: ["jcode-d"]
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-20
updated: 2026-12-20
doing_since: "2026-12-20T15:43"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
held_by: ["jcode-d"]
---

## Goal
setup-explicit-confirm-test.sh and setup-crowdsec-bouncer-key-test.sh pass on a developer Mac as they do on CI's Ubuntu.

## Purpose
Agents run the Harness Selftest steps locally before pushing; a test that fails on the Mac for an unrelated reason hides real failures.

## Principle
Diagnose each cause first; make the test portable (or skip it with a stated reason only if it needs Linux-only behaviour it actually tests).

## Details
Seen 2026-12-20 on master 1b124210f+ and also on 252de850e^1, so not from 404pxw. setup-explicit-confirm: 'script: illegal option -- c' (BSD script). setup-crowdsec-bouncer-key: 'stale key: expected api_key: fake-new-bouncer-key-539, got api_key: stale-key-from-a-previous-install' (maybe BSD sed or the nb_NO locale, as in 5yatnm).

## Depends on

## Acceptance
- [ ] Each failure's cause is recorded
- [ ] Both tests pass on the Mac in the shell that failed, and still pass in Harness Selftest on CI

## Notes


## History
- 2026-12-20T15:43 todo -> doing/active (take)
