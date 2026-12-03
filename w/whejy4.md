---
id: whejy4
title: "A cancelled run's fleet marker blocks other candidates for 4 hours"
state: "doing"
type: feature
priority: ""
assignee: ["kestrel"]
labels: []
group: ""
rank: "zzzzzzzzzzxv"
created: 2026-12-03
updated: 2026-12-03
doing_with: "ey4h3k"
doing_since: "2026-12-03T14:32"
stage: "active"
model: "claude-opus-5-5"
branch: "pipeline-fixes"
worktree: "/Users/jhf/ssb/statbus_k"
---

## Goal
A fleet-host marker counts as live only while the job that wrote it runs, so a cancelled job never blocks another candidate.

## Purpose
Fleet 47052961538 (df0450e6) waited the full 20 minutes and failed: /root/fleet-active held 060b6ae2.47050447969-smoke-0-happy-install-2150 from smoke run 47050447969, cancelled at 06:31 UTC with no guest left behind. ops/lxd-fleet/fleet-busy.sh ignores a marker only after LXD_STALE_S (14400 s, 4 h), so one cancel blocks every other candidate for hours and the ladder fails for a reason unrelated to the release.

## Principle
Liveness comes from the writer, not from age: the marker names its GitHub run id, and the waiting step (which has gh) can ask whether that run is still in progress. Keep the age bound only as the fallback when the run cannot be queried, and name the marker and its run in the wait message. Do not delete other candidates' markers while their run is in progress.

## Details
Marker format: <safe-tag>.<run-id>-<job>-<pid>. Wait step: 'Wait only for a DIFFERENT candidate on the box (bounded 20 minutes)'; the check runs on the host via ssh fleet-busy.sh SAFE_TAG. Workaround 07:15: removed that one marker by hand (its run cancelled, no guest), re-dispatched fleet 47056484921. Cancelled jobs evidently skip marker removal; check whether it runs under if: always() / cancelled().

## Depends on

## Acceptance
- [x] A selftest with a marker whose run is completed/cancelled reports not busy, red before the fix and green after
- [x] A selftest with a marker whose run is in_progress still reports busy
- [ ] A real cancelled fleet or smoke run on the LXD host leaves no marker that blocks the next candidate's run

## Notes


check 1: 4717665: lxd-admission-test marker of cancelled run 1 passed as finished -> not busy; red before fix 'FAIL: marker of a finished (cancelled) run blocked', green after
check 2: 4717665: same selftest, run 2 not passed (in progress) -> busy, message names marker and run
Check 3 needs a real cancelled fleet/smoke run on the LXD host; left open per coordinator (CI-only, no host access). Workflow drain step now asks gh run view for each foreign marker's run (real run 47050447969 reports completed/cancelled, the case from the incident).
landed 4717665 on master 2026-12-03: lxd-fleet: a cancelled run's marker no longer blocks other candidates (whejy4)
## History
- 2026-12-03T14:32 todo -> doing/active (take with ey4h3k)
