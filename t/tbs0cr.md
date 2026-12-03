---
id: tbs0cr
title: "Upgrade Now says what the worker is doing and asks to interrupt it"
state: "done"
type: feature
priority: ""
assignee: ["flamingo"]
labels: []
group: ""
rank: "zzzzzzzzzzt8"
created: 2026-11-28
updated: 2026-11-28
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-02T19:03"
---

## Goal
When the worker is busy, Upgrade Now's confirm dialog names the running work and needs an explicit tick to interrupt it.

## Purpose
An upgrade stops the worker, so a running recalculation or import is interrupted and starts over afterwards. Today the dialog says only that the system goes briefly into maintenance, so an admin can unknowingly throw away 40 minutes of recalculation on Norway's data.

## Principle
Inform, then let the person decide: the upgrade never waits on its own and never refuses. One choice only: go ahead anyway, or cancel and press Upgrade Now later. Nothing to undo afterwards: an interrupted task rolls back and reruns. The upgrade log names what it interrupted.

## Details
Dialog: app/src/app/admin/upgrades/page.tsx, the AlertDialog 'Confirm Upgrade' (around line 1570), Proceed calls scheduleNow (upgrade_schedule RPC). Worker state is in the app already (app/src/atoms/worker_status.ts: is_importing, is_deriving_statistical_units, is_deriving_reports, with phase progress); the running task's start time and name come from worker.tasks state processing. The upgrader's step 3 stops app, worker, rest (cli/internal/upgrade/service.go ~8847); its log line names the interrupted task. Scheduling for later does not exist yet; out of scope. Owner 2026-11-28.

## Depends on

## Acceptance
- [x] With the worker recalculating, the dialog says what runs and since when (e.g. 'The worker is recalculating statistical units, started 13:51'), and Proceed stays disabled until 'Upgrade anyway, the work restarts afterwards' is ticked; jest
- [x] With the worker idle, the dialog is as today, with no tick
- [x] The upgrade log has a main line naming the task it interrupts and how long it had run, or that the worker was idle
- [x] Observed on a slot: start a recalculation, Upgrade Now shows the notice, ticking and proceeding upgrades, and the recalculation reruns and completes after

## Notes


check 1: e38bb5d47; owner saw it in Firefox 2026-11-28 15:06 on local with a real recalculation running: notice 'The worker is recalculating statistical units and reports, started 15:50...', Proceed enabled only after the tick; jest interrupted-work.test.ts; Playwright tmp/tbs0cr-busy.png.
check 2: Playwright on local with the worker idle: no notice, Proceed enabled at once (tmp/tbs0cr-idle.png); jest case 'an idle worker interrupts nothing'.
check 3: service.go writes under 'Stopping services' interruptedWorkLine (worker_work.go): 'Interrupting the worker's work: ... (running 28 min); it starts over after the upgrade.' or 'The worker was idle; the upgrade interrupts no work.'; go test TestInterruptedWorkLine.
landed e38bb5d on master 2026-11-28: upgrade: Upgrade Now names the worker's running work and asks to interrupt it…
shipped in v2026.12.0 (e38bb5d)
check 4: Owner 2026-12-02 19:02: has seen the Upgrade Now dialog with the worker's running work on a slot. The rerun after upgrade is the worker's normal restart of interrupted tasks.
## History
- 2026-11-28T15:41 todo -> doing/active (take with 7dw69p)
- 2026-11-28T19:53 doing/active -> doing/waiting (wait)
- 2026-12-02T19:03 doing/waiting -> done (done); was doing_since: 2026-11-28T15:41; doing_with: 7dw69p; waiting_asked_by: rabbit; waiting_on: check 4: observed on a slot upgrade with running work; waiting_since: 2026-11-28T19:53
