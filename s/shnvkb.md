---
id: shnvkb
title: "sb upgrade apply records who scheduled the upgrade"
state: "done"
type: feature
priority: ""
assignee: ["slot-d-worker"]
labels: []
group: ""
rank: "zzzzzzzzzzz4"
created: 2026-12-05
updated: 2026-12-05
model: "claude-opus-5-5"
branch: "upgrade-actor"
worktree: "/Users/jhf/ssb/statbus_d"
done_at: "2026-12-16T19:42"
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
- [x] A test shows ./sb upgrade apply writes its actor to scheduled_by, failing before the change
- [x] On a guest, /admin/upgrades shows that actor for an upgrade scheduled with ./sb upgrade apply

## Notes


check 1: 7bc13b235: test 467 case 5 red (actor/scheduled_by 'upgrade-service', tmp/test-shnvkb-467-red.log, DB at the parent migration) then green './sb upgrade apply' with operator_present f and operator winning; livedb TestShnvkbOneShotVerbRecordsItselfAsScheduler red with the set_config disabled (scheduled_by = upgrade-service) and green
check 2: guest manual-ua3 (LXD 5.222.129.167), v2026.12.1 -> 7bc13b235 -> f1bc78f4a (probe: failing migration), 2026-12-16: /admin/upgrades row 3 'Scheduled: ... by ./sb upgrade apply' (scheduled with the branch binary) in Chromium and Firefox; row 2, scheduled by v2026.12.1's binary, still reads 'by unknown' (tmp/ua-shots/ua3-*-0-initial.png)
Landed on master f8e3c4d2e (td72fg b0eb0e069, 13jcq7 39c76d070+581df2921, ac9968 dcdb6201d+26a71caf7+3f504d0e4, shnvkb f4be9cdfb+fdb835107, re-timestamp to 20261216183000 f8e3c4d2e). Branch fast-tests 49875221449 success (after an Ubuntu mirror-sync rerun); local go test, test 467, app lint/tsc/jest 778, doc/db unchanged.
landed f4be9cd on master 2026-12-16: upgrade: ./sb upgrade apply, schedule and dismiss name themselves as the…
landed fdb8351 on master 2026-12-16: test: the floor down/up livedb tests restore the state-log trigger they rewrite…
## History
- 2026-12-16T15:10 todo -> doing/active (take with 13jcq7)
- 2026-12-16T19:42 doing/active -> done (done); was doing_since: 2026-12-16T15:10; doing_with: 13jcq7
