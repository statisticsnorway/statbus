---
id: shnvkb
title: "sb upgrade apply records who scheduled the upgrade"
state: "doing"
type: feature
priority: ""
assignee: ["slot-d-worker"]
labels: []
group: ""
rank: "zzzzzzzzzzzt"
created: 2026-12-05
updated: 2026-12-05
doing_since: "2026-12-16T15:10"
doing_with: "13jcq7"
stage: "active"
model: "claude-opus-5-5"
branch: "upgrade-actor"
worktree: "/Users/jhf/ssb/statbus_d"
---

## Goal
An upgrade scheduled with ./sb upgrade apply shows who scheduled it on /admin/upgrades, not 'unknown'.

## Purpose
duckling's guest run on 2026-12-04 (guest manual-ua, upgrade-actor d123d447) showed scheduled_by 'unknown' for ./sb upgrade apply, so an operator cannot tell a manual apply from an automatic one.

## Principle
The command records itself as actor the same way ./sb install does for completions (13jcq7); no guessed names.

## Details
Migration 20261201232231_an_upgrade_names_who_scheduled_it added scheduled_by. Found while proving 13jcq7/ac9968; not part of that change.

## Depends on

## Acceptance
- [x] A Go or SQL test shows ./sb upgrade apply writes its actor to scheduled_by, failing before the change
- [ ] On a guest, /admin/upgrades shows that actor for an upgrade scheduled with ./sb upgrade apply

## Notes


check 1: 7bc13b235: test 467 case 5 red (actor/scheduled_by 'upgrade-service', tmp/test-shnvkb-467-red.log, DB at the parent migration) then green './sb upgrade apply' with operator_present f and operator winning; livedb TestShnvkbOneShotVerbRecordsItselfAsScheduler red with the set_config disabled (scheduled_by = upgrade-service) and green
## History
- 2026-12-16T15:10 todo -> doing/active (take with 13jcq7)
