---
id: pbemqb
title: "Two install-recovery self-tests fail on a developer Mac"
state: "done"
type: feature
priority: ""
assignee: ["jcode-d"]
labels: []
rank: "zzzzzzzzzzys"
created: 2026-12-20
updated: 2026-12-20
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
held_by: ["jcode-d"]
done_at: "2026-12-20T15:53"
---

## Goal
setup-explicit-confirm-test.sh and setup-crowdsec-bouncer-key-test.sh pass on a developer Mac as they do on CI's Ubuntu.

## Purpose
Agents run the Harness Selftest steps locally before pushing; a test that fails on the Mac for an unrelated reason hides real failures.

## Principle
Diagnose each cause first; make the test portable (or skip it with a stated reason only if it needs Linux-only behaviour it actually tests).

## Details
Seen 2026-12-20 on master 1b124210f+ and also on 252de850e^1, so not from 404pxw. setup-explicit-confirm: 'script: illegal option -- c' (BSD script). setup-crowdsec-bouncer-key: 'stale key: expected api_key: fake-new-bouncer-key-539, got api_key: stale-key-from-a-previous-install' (maybe BSD sed or the nb_NO locale, as in 5yatnm).

## Depends on

## Acceptance
- [x] Each failure's cause is recorded
- [x] Both tests pass on the Mac in the shell that failed, and still pass in Harness Selftest on CI

## Notes


check 1: Causes recorded in the note and ~/ssb/statbus_pbemqb/tmp/journal.md. explicit-confirm: util-linux 'script -c/-e' is absent from BSD script; BSD script ends the tty input when the pipe ends; bash on PATH is 3.2, so sourcing fails at declare -A, and two checks passed vacuously. bouncer-key: the same bash 3.2, then GNU 'sed -i' in ensure_bouncer_registered (BSD sed reads the expression as -i's suffix). Red logs: tmp/pbemqb/red-*.log.
Fix 417fb543d on master. test/install-recovery/lib/host-shell.sh: BASH4 is the first bash 4+ on PATH; in_pty drives util-linux or BSD script, and the command releases its own input when it finishes. The key step's sed writes to a temp file and back with cat, keeping owner and mode. Both tests pass in the failing shell (/bin/bash 3.2 first on PATH) and in a homebrew-bash shell (tmp/pbemqb/green-*.log); setup-crowdsec-bouncer-order passes too.
landed 417fb54 on master 2026-12-20: fix(harness): setup-explicit-confirm and setup-crowdsec-bouncer-key pass on a…
check 2: 417fb543d: both pass on the Mac in the failing shell (/bin/bash 3.2 first on PATH) and in a homebrew-bash shell; Harness Selftest for that SHA: success (run 50677918294).
Reflection (open, 2026-12-20, bug): The ticket guessed BSD sed or locale for the key test; the first failure was bash 3.2 vs declare -A, which hid the BSD sed issue behind it. Gap: nothing says local harness tests must not assume the PATH bash is 4+ on macOS.
## History
- 2026-12-20T15:43 todo -> doing/active (take)
- 2026-12-20T15:53 doing/active -> done (done); was doing_since: 2026-12-20T15:43
