---
id: 5yatnm
title: "lxd-stop-running-jobs test: completed-before precondition failed once"
state: "done"
type: feature
priority: ""
assignee: ["jcode-d"]
labels: []
rank: "zzzzzzzzzzzn"
created: 2026-12-20
updated: 2026-12-20
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
held_by: ["jcode-d"]
done_at: "2026-12-20T15:38"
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
- [x] The failure is reproduced under load and recorded with its cause
- [x] After the fix, 300 runs under the same load pass

## Notes

Cause (tmp/journal.md in ~/ssb/statbus_5yatnm): the precondition grepped `jobs` for 'Exit 3', which bash 5 translates under LC_ALL=nb_NO.UTF-8 ('Avsluttet 3'). Which bash runs depends on PATH: one agent shell had /bin/bash 3.2 (no translations), another homebrew bash 5.3. That explains 'failed once, three reruns passed' on one machine. Red: 300/300 failed under 8 niced busy loops in the homebrew-bash shell (tmp/5yatnm/red-300.log). The marker-then-sleep-1 timing did not reproduce in the C locale: 300/300 passed (red-C-300.log). It is still replaced with the observable state. Fix 7a92856b1 on master: the fixture runs under LC_ALL=C, it writes READY once its own table lists the job as 'Exit 3', and the harness sends TERM then, with no sleep.

check 1: 300/300 failed under load in the homebrew bash 5.3 + nb_NO shell: the localized 'Exit 3' (tmp/5yatnm/red-300.log); cause recorded in the note.

check 2: 7a92856b1: 300/300 passed under the same load in the same shell (tmp/5yatnm/green-300.log); the full lxd-stop-running-jobs-test.sh passes.

landed 7a92856 on master 2026-12-20: fix(harness): lxd-stop-running-jobs completed-before waits for the job listed as…

Harness Selftest on 7a92856b1: success (run 50676368304).


Reflection (open, 2026-12-20, bug): The ticket's hypothesis pointed at timing ('reaped or dropped'), so under load I expected a race. The real cause was locale: `jobs` text is translated by bash 5, and which bash runs depends on PATH, which differs between an agent's foreground and background shells. A note that test fixtures parsing builtin output need LC_ALL=C would have found it at once.
## History
- 2026-12-20T15:38 todo -> doing/active (take)
- 2026-12-20T15:38 doing/active -> done (done); was doing_since: 2026-12-20T15:38
