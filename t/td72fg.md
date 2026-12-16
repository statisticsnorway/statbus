---
id: td72fg
title: "Upgrade log writes a step and its result on one line"
state: "done"
type: feature
priority: ""
assignee: ["slot-d-worker"]
labels: []
group: ""
rank: "zzzzzzzzzzy"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-16T19:42"
---

## Goal
The upgrade log shows 'Applying migration X ... ok (219ms)' once, not the start line and then the whole line again with the result.

## Purpose
Owner review of no.statbus.org (2026-12-03): every migration appears twice in the upgrade log, doubling its length and hiding what happened.

## Principle
A log line states one event once. Where a step prints a start and a result, the log holds the start until its result arrives on the same line (or writes the result alone if other output came between). Terminal output may stay live.

## Details
Seen on no.statbus.org /admin/upgrades log: '12:21:22 Applying migration 20261202134447_... ...' then '12:21:23 Applying migration 20261202134447_... ... ok (219ms)'. Timestamped log writer in cli (upgrade/install log).

## Depends on

## Acceptance
- [x] An upgrade log on a guest shows each migration once, with its result and duration, and a failing migration still shows its error

## Notes


Rebased on master as 5d2d3443b on branch upgrade-actor, not pushed.
upgrade-actor d123d4472 (td72fg 74a805715, 13jcq7 df6eb6720+f8704b14a, ac9968 d123d4472) on origin/master. GitHub: Go Test 47396414987 success, app build & lint 47396417059 success. Fast Tests 47396421097: fast SQL suite 148/148 passed (incl. 131_statbus_442), daemon floor oracle passed, then the job hit its 30-min timeout in Live-database tests (Start services built images for 11.5 min; same for branches jo-location-repro and fix-invalid-identifiers). Local: go test, app jest 49/49, tsc, test-livedb live=0, 467 passed. Guest run waits for the owner.
Guest manual-ua2 (v2026.12.1 -> e9672cc1d): the row log shows each of the 27 boot migrations once, 'Applying migration X ...' then '... ok (Nms)'. A failing migration on a guest is not yet shown.
check 1: guest manual-ua3 (LXD 5.222.129.167), v2026.12.1 -> 7bc13b235 -> f1bc78f4a (probe: failing migration), 2026-12-16: row 2's log shows each of 27 boot migrations once, 'Applying migration X ...' then '... ok (Nms)'; row 3's log: 'Applying migration 20261216153500_ua_probe_a_migration_that_fails.up.sql ...', 'O migrate ERROR:  P0001: ua probe: this migration fails on purpose', '... failed after 20.226s', then the rollback (tmp/ua3-logs/)
Landed on master f8e3c4d2e (td72fg b0eb0e069, 13jcq7 39c76d070+581df2921, ac9968 dcdb6201d+26a71caf7+3f504d0e4, shnvkb f4be9cdfb+fdb835107, re-timestamp to 20261216183000 f8e3c4d2e). Branch fast-tests 49875221449 success (after an Ubuntu mirror-sync rerun); local go test, test 467, app lint/tsc/jest 778, doc/db unchanged.
landed b0eb0e0 on master 2026-12-16: upgrade: a migration's result line adds only its outcome after its start…
landed 3f504d0 on master 2026-12-16: app: the upgrade Log panel offers Summary and All output, and a missing log says…
## History
- 2026-12-03T11:23 todo -> doing/active (take with 13jcq7)
- 2026-12-16T19:42 doing/active -> done (done); was doing_since: 2026-12-03T11:23; doing_with: 13jcq7
