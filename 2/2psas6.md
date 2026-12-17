---
id: 2psas6
title: "Daemon boot opens the site during a held rollback"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzzp"
created: 2026-12-16
updated: 2026-12-16
model: "claude-opus-5-5"
branch: "fix/pzrav8-upgrader-after-install-rollback"
worktree: "/Users/jhf/ssb/statbus_a"
done_at: "2026-12-16T18:40"
---

## Goal
A daemon boot keeps the maintenance file while a held rollback's marker exists, until ./sb install settles it.

## Purpose
cleanStaleMaintenance removed the maintenance file whenever no row was in_progress. A held restore failure writes its row 'failed', so any daemon boot (a reboot, a unit restart, ./sb install restarting the upgrader) opened the site on a database whose restore had failed.

## Principle
The site stays closed while any upgrade marker exists or cannot be read, as clearStaleReadOnlyWindow already does. No per-phase special cases.

## Details
Found by the pzrav8 arc rollback-restore-failed-install (run 49847223626): with install now starting the upgrader, the daemon booted on the hold and the arc saw 'maintenance is off during the hold'. Fix in cleanStaleMaintenance (service.go): leave the file when ReadFlagFile returns a marker or an error.

## Depends on

## Acceptance
- [x] Live-DB Go test TestCleanStaleMaintenanceKeepsTheSiteClosedWhileAnUpgradeMarkerIsHeld fails without the fix and passes with it
- [x] Arc rollback-restore-failed-install passes with the upgrader restarted after the injected install, maintenance still on during the hold

## Notes


check 1: RED tmp/test-pzrav8-maint-red.log: without the fix the file is removed with the held marker present; GREEN tmp/test-pzrav8-maint-green.log (go test -tags livedb, slot a).
check 2: Run 49866208512 at f6250cf1d: rollback-restore-failed-install passes; it asserts maintenance on during the hold and the upgrader active after the injected install (failed before the fix in run 49847223626: 'maintenance is off during the hold'). https://github.com/statisticsnorway/statbus/actions/runs/49866208512
landed on master as f6250cf1d 2026-12-16 (with pzrav8 eaca58a33, 2psas6/8bcy70 443d21453); master CI to follow.
landed 443d214 on master 2026-12-16: fix(upgrade): a held rollback keeps the site closed and ./sb install reports it…
master CI on f6250cf1d: all 20 runs success (Fast Tests, Go Test, Images, Test Smoke, Harness Selftest, app build & lint).
## History
- 2026-12-16T17:33 todo -> doing/active (take with ck1crs)
- 2026-12-16T18:17 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-16T18:18 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_test
- 2026-12-16T18:40 doing/review -> done (done); was doing_since: 2026-12-16T17:33; doing_with: ck1crs; review_by: rabbit; review_since: 2026-12-16T18:17
