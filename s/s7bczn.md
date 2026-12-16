---
id: s7bczn
title: "Upgrade log reads the worker's queue from the command registry"
state: "done"
type: feature
priority: ""
assignee: ["slot-d-worker"]
labels: []
group: ""
rank: "zzzzzzzzzzx8"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_a"
done_at: "2026-12-16T19:42"
---

## Goal
The upgrade log names the worker work an upgrade interrupts instead of failing to read it.

## Purpose
workerWorkQuery filters worker.tasks.queue, which does not exist (queue lives on worker.command_registry), so every upgrade logs 'Reading the worker's running work ... failed (continuing)' (seen in ck1crs 0-no-egress recreate, 2026-12-03).

## Principle
Same source as the app's interrupted-work.ts (public.worker_task, queue from the command registry); positive livedb test of the returned rows.

## Details
cli/internal/upgrade/worker_work.go workerWorkQuery; app/src/app/admin/upgrades/interrupted-work.ts reads public.worker_task.

## Depends on

## Acceptance
- [x] A livedb test with a processing import_job task returns it from readWorkerWork, red before the fix and green after

## Notes


check 1: local commit 1de0804d5: TestReadWorkerWorkReturnsProcessingAnalyticsTask red (tmp/s7bczn-red.log: column t.queue does not exist) and green after (tmp/s7bczn-green.log). Present since v2026.12.0 (e38bb5d47).
check 1: pushed 1de0804d5
Guest proof: guest manual-ua3 (LXD 5.222.129.167), v2026.12.1 -> 7bc13b235 -> f1bc78f4a (probe: failing migration), 2026-12-16. Row 3 log (stopped by a binary with 1de0804d5): 'The worker was idle; the upgrade interrupts no work.' where v2026.12.1 logged 'failed (continuing): ERROR: column t.queue does not exist'. See q2bfs4 check 1.
Landed on master f8e3c4d2e (td72fg b0eb0e069, 13jcq7 39c76d070+581df2921, ac9968 dcdb6201d+26a71caf7+3f504d0e4, shnvkb f4be9cdfb+fdb835107, re-timestamp to 20261216183000 f8e3c4d2e). Branch fast-tests 49875221449 success (after an Ubuntu mirror-sync rerun); local go test, test 467, app lint/tsc/jest 778, doc/db unchanged.
## History
- 2026-12-03T00:41 todo -> doing/active (take)
- 2026-12-03T00:42 doing/active -> doing/review (review: dromedary ticked the last own check)
- 2026-12-03T00:42 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-03T07:27 handed to rabbit: dromedary's session went silent (last seen 2026-12-01 10:33)
- 2026-12-16T19:42 doing/review -> done (done); was doing_since: 2026-12-03T00:41; review_by: rabbit; review_since: 2026-12-03T00:42
