---
id: pprqev
title: "Reset works whenever it is pressed, also while the worker is busy"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzj"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T20:42"
---

## Goal
Reset at any moment stops the worker's running work first, then deletes, and leaves the system clean and consistent.

## Purpose
Owner 2026-12-02: an installation (Mozambique, local or cloud) ran reset while the worker was in the middle of work and was left in a bad state. Nobody should have to time a reset right.

## Principle
Reset coordinates with the worker, never races it: it stops import jobs and recalculations in progress (an interrupted task rolls back), deletes in one consistent step, and leaves no queued task that refers to deleted rows. The person is told what was stopped. Follow the interrupt pattern of Upgrade Now (tbs0cr): name the running work, then go ahead.

## Details
public.reset(confirmed, scope) (SECURITY DEFINER since vhz18x, admin only) today never checks worker.tasks or import_job state; it deletes import_job WHERE id > 0 among others. ppy1eb fixed a deadlock deleting one job while the worker processes it; worker_tasks, worker.base_change_log, statistical_unit facet state are involved. Reproduce first: a test that starts an import (or recalculation), runs reset mid-way, and shows the bad state.

## Depends on

## Acceptance
- [x] A test reproduces today's bad state: reset during a running import (and during a recalculation) leaves inconsistent rows or failed tasks; red on master
- [x] After the fix, the same test ends with an empty, consistent register: no import jobs, no units, no pending task that refers to deleted rows, and the worker idle and healthy
- [x] The reset page names the work it stops before the person confirms
- [x] Observed on a slot: start a large import, press reset mid-processing, then a new import runs to completion

## Notes


Delegated 2026-12-02 18:53 to a worker in statbus_a (freed by flamingo, on master 95f8f4f9b). Stopping a job (hzxry8) follows in the same slot, sharing the interrupt mechanism.


Red on master 95f8f4f9b: (a) slot a, reset as admin (role lock_timeout 8s) during a 120k-row import fails 'canceling statement due to lock timeout', nothing reset (tmp/pprqev/RED-master-reset-mid-import.txt in statbus_a). (b) test 453 (tmp/pprqev/RED-test-453-master.out): reset mid-recalculation leaves 26 unfinished analytics tasks + 3000 rows in statistical_unit_staging; the next 282-unit import ends with 3000 statistical_units (ghosts of deleted data flushed back).
check 1: test/sql/453 red on master 95f8f4f9b: reset mid-recalculation leaves 26 unfinished analytics tasks and 3000 staged rows; next import shows 3000 statistical_units for 282 legal units; slot a reset mid-import fails on lock timeout (tmp/pprqev/RED-*)
check 2: b60ce4d62: test 453 green 3x: after reset mid-import and mid-recalculation, 0 import jobs/units, 0 unfinished import/analytics tasks, 0 failed, change log and staging empty, facet/history state fresh, worker session ended; next import 282 LU -> 564 statistical units and facets equal a full recount
check 4: slot a b60ce4d62: 120k-row brreg import at processing_data 16000 rows, reset as admin (lock_timeout 8s) took 0.67s, register empty (tmp/pprqev/fix-big-*); then a 47034-row import finished: 47034 LU, 94072 statistical units, 0 failed tasks (tmp/pprqev/fix-after-import.txt)
check 3 built, not yet browser-observed: reset dialog reads public.worker_task when opened (readInterruptedWork shared with Upgrade Now) and shows 'The worker is <work>, started HH:MM. Reset stops it first, and that work is discarded with the data.' No tick required (principle: name it, then go ahead). jest resetStopsWorkText. Also: doc/db import_analyse_enterprise_link_* are stale from 1dcbffe4f's migration (not regenerated), left uncommitted.
landed b60ce4d on master 2026-12-02: db: reset stops the worker's running work first (pprqev)
Review (hibiscus 19:32): accepted b60ce4d62 (stop_work_for_reset reuses migrate up's turn-taking; test 453 red/green; slot a 120k import reset in 0.67s). No tick box on reset: its confirmation already is the deliberate step, and the owner's principle is name the work, then go ahead. Check 3 needs a browser look: dromedary does it first on slot a. Fast Tests on bc7009162 pending.
check 3: Observed on slot a (dev server, 38353276c): with a 120k-row import running, the reset dialog shows 'The worker is running an import, started 20:35. Reset stops it first, and that work is discarded with the data.' before Continue; Continue -> 'System Reset OK', register empty (0 LU/SU, change log empty). Chromium and Firefox: tmp/pprqev/reset-dialog-{chromium,firefox}.png, reset-done-*.png, browser-run.log; script tmp/pprqev/reset-dialog-browser.mjs
landed 3835327 on master 2026-12-02: app: the worker's running import reads 'running an import' (pprqev)
## History
- 2026-12-02T18:53 todo -> doing/active (take with t0fefx)
- 2026-12-02T20:42 doing/active -> done (done); was doing_since: 2026-12-02T18:53; doing_with: t0fefx
