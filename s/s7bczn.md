---
id: s7bczn
title: "Upgrade log reads the worker's queue from the command registry"
state: "doing"
type: feature
priority: ""
assignee: ["dromedary"]
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-03
updated: 2026-12-03
doing_since: "2026-12-03T00:41"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_a"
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
- [ ] A livedb test with a processing import_job task returns it from readWorkerWork, red before the fix and green after

## Notes


## History
- 2026-12-03T00:41 todo -> doing/active (take)
