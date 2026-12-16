---
id: gy0vh4
title: "Rollback restore writes the database volume while postgres runs"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-16
updated: 2026-12-16
doing_since: "2026-12-16T18:14"
doing_with: "ck1crs"
stage: "review"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
review_by: "rabbit"
review_since: "2026-12-16T18:45"
---

## Goal
The rollback writes the snapshot into the database volume only while db, app, worker and rest are stopped, checked right before the write.

## Purpose
The rollback stops the services before its restore, but a slow restore leaves time for someone to start app, which starts db with it; the 1395y7 walk saw the rsync run under that live postgres (install saw 'could not open file base/18080/2601: Permission denied' afterwards).

## Principle
Check the state right before the destructive step; a live service holds the rollback closed with the volume untouched, and ./sb install restores again. No new hold kind: it is rollback-clients-live (ROLLBACK_FAILED_SERVICES_NOT_STOPPED).

## Details
Found on manual box hib-1395y7, 2026-12-16 (statbus_a tmp/1395y7-walk/stage2.log). Fix in cli/internal/upgrade/exec.go: verifyRestoreVolumeIdle before the rsync, RecoveryClientsLiveError.SnapshotNotRestored; restoreAndFinalize says the snapshot was not restored. Ships with pzrav8 on branch fix/pzrav8-upgrader-after-install-rollback.

## Depends on

## Acceptance
- [x] A unit test with db or app running gets a rollback-clients-live error and no write into the volume, and with all stopped the snapshot is written; red before the fix, green after
- [x] The rollback-clients-live-install arc (client started during the restore) holds and plain ./sb install rolls back to the source, at the fix's SHA

## Notes

check 1: cli/internal/upgrade/restore_volume_idle_test.go: db+app running and db alone running return RecoveryClientsLiveError{SnapshotNotRestored} naming them and the shim sees no 'docker run ... :/dest'; all stopped writes. Red without the check (statbus_a tmp/test-restore-idle-red.log: written = true with db running), green with it (tmp/test-restore-idle-green.log).


check 1: cli/internal/upgrade/restore_volume_idle_test.go: db+app running and db alone running return RecoveryClientsLiveError{SnapshotNotRestored} naming them and the shim sees no 'docker run ... :/dest'; all stopped writes. Red without the check (statbus_a tmp/test-restore-idle-red.log: written = true with db running), green with it (tmp/test-restore-idle-green.log). Full ./internal/upgrade and ./cmd pass (tmp/test-restore-idle-pkg2.log).
check 2: Run 49872410857 at 691aaabd3: rollback-clients-live-install passes; the upgrade log on the box shows 'Restoring database from ~/statbus-upgrade-snapshots/pre-upgrade-active ... not started' and 'The database snapshot was not restored: the database or its clients were running', then the rollback-clients-live hold, then plain ./sb install to rolled_back with the upgrader running. restore-failed and schema-floor arcs pass too. Log: statbus_a tmp/gy0vh4-arc-clients-live.log
landed 691aaabd3 on master 2026-12-16; master CI to follow.
## History
- 2026-12-16T18:14 todo -> doing/active (take with ck1crs)
- 2026-12-16T18:45 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-16T18:45 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_test
