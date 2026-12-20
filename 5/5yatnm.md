---
id: 5yatnm
title: "lxd-stop-running-jobs test: completed-before precondition failed once"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-20
updated: 2026-12-20
---

## Goal
The completed-before case in lxd-stop-running-jobs-test.sh sets up its precondition so it passes on every run.

## Purpose
A Harness Selftest that fails at random hides real failures and costs a CI rerun.

## Principle
Diagnose the race and make the setup wait for the observable state it needs; no retries or longer sleeps as the fix.

## Details
On macOS, 2026-12-20, master 1b124210f+: one run printed 'FAIL completed-before: the finished job was still LISTED at selection (precondition): got 0 want 1'; three reruns passed. The test writes a marker, then the job exits 3, then the harness sleeps 1 s and sends TERM. Hypothesis: bash had either not yet reaped the job (still Running) or had already reported and dropped it before the TERM handler ran 'jobs'. Reproduce under CPU load (e.g. 300 runs) before fixing.

## Depends on

## Acceptance
- [ ] The failure is reproduced under load and recorded with its cause
- [ ] After the fix, 300 runs under the same load pass

## Notes
