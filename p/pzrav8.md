---
id: pzrav8
title: "sb install leaves the upgrader stopped after it rolls back a held upgrade"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzws"
created: 2026-12-16
updated: 2026-12-16
model: "claude-opus-5-5"
branch: "fix/pzrav8-upgrader-after-install-rollback"
worktree: "/Users/jhf/ssb/statbus_a"
done_at: "2026-12-16T18:40"
---

## Goal
After plain ./sb install completes a rollback (exit 75), the upgrader unit runs again whenever it was enabled before install quiesced it.

## Purpose
Install SIGKILLs the upgrader before recovery and restarts it in a deferred closure, but rollback() ends the process with os.Exit(75), which skips the defer. The box then serves, but no upgrade service runs until a reboot, so it takes no further upgrades.

## Principle
Keep exit 75 and install.sh's rolled-back banner. Restart the unit before the process exits, using the same closure and was-enabled rule. The daemon keeps its own exit 75 under systemd.

## Details
Seen on manual box hib-1395y7 (1395y7 walk, statbus_a/tmp/1395y7-walk/stage3.log): unit enabled, inactive since the SIGKILL at 16:01:05. Exit at service.go rollback() tail; closure at cli/cmd/install_upgrade.go stopRestartUpgradeUnit. Arcs rollback-restore-failed-install and rollback-schema-floor-failure accept exit 75 and do not check the unit.

## Depends on

## Acceptance
- [x] The arcs that end with ./sb install exit 75 assert the upgrader unit is active afterwards: red on master, green with the fix.
- [x] cd cli && go test ./internal/upgrade -run TestExitRolledBack passes: the registered before-exit work runs, then exit 75; with none registered, exit 75 alone.

## Notes


RED: branch fix/pzrav8-upgrader-after-install-rollback, test-only commit 68b597482 adds arc rollback-clients-live-install and makes it and the restore-failed and schema-floor arcs wait for a new upgrader boot after ./sb install (arc_wait_unit_active). Harness run 49842926967 at 68b597482. Fix 1798ba3f3: Service.exitRolledBack runs the caller's before-exit work, install registers the upgrader restart; Go tests TestExitRolledBack* pass, ./internal/upgrade and ./cmd suites pass (tmp/test-pzrav8-go.log).
check 2: TestExitRolledBackRunsBeforeExitWorkThenExits75 and TestExitRolledBackWithoutBeforeExitWorkExits75 pass at 1798ba3f3; full ./internal/upgrade and ./cmd suites pass (tmp/test-pzrav8-go.log). Behavioral red/green is check 1 (arcs).
RED confirmed: arc run 49846471653 at 68b597482 (tests only, no fix). All three arcs reach rolled_back via plain ./sb install (exit 75), then fail at the one new assertion: 'statbus-upgrader@statbus.service did not reach a post-rollback active within 90s (last observed: inactive)'. rollback-clients-live-install also proves its hold (marker rollback-clients-live, ROLLBACK_FAILED_SERVICES_NOT_STOPPED, clients stopped, maintenance on). Log: statbus_a/tmp/pzrav8-red-49846471653.log. GREEN run at 1798ba3f3 pending.
hibiscus 2026-12-16: check 2's test is now TestExitAfterRollback (8bcy70 replaced exitRolledBack with exitAfterRollback: one-shot degraded exits 1, otherwise 75, daemon 75). go test ./internal/upgrade -run TestExitAfterRollback passes: before-exit work runs, then the exit. Branch tip 691aaabd3 also carries 2psas6, 8bcy70 and gy0vh4; arcs at f6250cf1d (run 49866208512) and at 691aaabd3 queued.
check 1: Red: run 49846471653 (tests only, d7fc1a2a2) all three arcs fail only at arc_wait_unit_active, upgrader inactive. Green: run 49866208512 at f6250cf1d (with the fix): rollback-clients-live-install, rollback-restore-failed-install, rollback-schema-floor-failure all success, upgrader active after ./sb install. https://github.com/statisticsnorway/statbus/actions/runs/49866208512
landed on master as f6250cf1d 2026-12-16 (with pzrav8 eaca58a33, 2psas6/8bcy70 443d21453); master CI to follow.
landed d7fc1a2 on master 2026-12-16: test(install-recovery): rollback-clients-live-install arc; hold arcs require the…
landed eaca58a on master 2026-12-16: fix(upgrade): ./sb install starts the upgrader again when its recovery ends in a…
master CI on f6250cf1d: all 20 runs success (Fast Tests, Go Test, Images, Test Smoke, Harness Selftest, app build & lint).
Observation (snail, c1b7dx gate install-repairs-rollback, 2026-12-18): when ./sb install finishes a parked rollback, the unit restarts the upgrader via beforeRolledBackExit just before install's own exit 75, while install still holds the advisory lock. The new upgrader exits 1 'another upgrader is already running (advisory lock held)' and the supervisor restarts it a moment later. Same order on a server with systemd Restart=. One failed start per install-finished rollback: harmless today but a false failure in logs. Fix direction: release the lock (or exit) before triggering the restart.
## History
- 2026-12-16T16:11 todo -> doing/active (take with ck1crs)
- 2026-12-16T18:17 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-16T18:17 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_test
- 2026-12-16T18:40 doing/review -> done (done); was doing_since: 2026-12-16T16:11; doing_with: ck1crs; review_by: rabbit; review_since: 2026-12-16T18:17
