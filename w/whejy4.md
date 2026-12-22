---
id: whejy4
title: "A cancelled run's fleet marker blocks other candidates for 4 hours"
state: "doing"
type: feature
priority: ""
assignee: ["kestrel"]
labels: ["release-check"]
rank: "000000000013"
created: 2026-12-03
updated: 2026-12-03
doing_with: "ey4h3k"
doing_since: "2026-12-03T14:32"
stage: "asked"
model: "claude-opus-5-5"
branch: "pipeline-fixes"
worktree: "/Users/jhf/ssb/statbus_k"
asked_what: "**Next release?** whejy4: a cancelled fleet run's marker no longer blocks other candidates for 4 hours.\n\nThe fix is on master (4717665, 2026-12-03), with self-tests that went red and then green. Only check 3 is open: one real cancelled fleet or smoke run on the LXD host leaves no marker behind. No new code is needed.\n\n- **A. Yes, tag next-release:** checked during that release's ladder by cancelling one smoke run on purpose and starting the next one. It costs one smoke run, which we'd run anyway.\n- **B. Wait:** it stays open until a cancel happens by chance.\n\nI recommend A, since it costs almost nothing."
asked_for: "jhf"
asked_since: "2026-12-22T14:19"
asked_by: "hibiscus"
asked_check: "3"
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

## Questions
- 2026-12-21T17:47 question 1 by hibiscus to jhf (check 3):
  **Next release?** whejy4: a cancelled fleet run's marker no longer blocks other candidates for 4 hours.
  
  The fix is on master (4717665, 2026-12-03), with self-tests that went red and then green. Only check 3 is open: one real cancelled fleet or smoke run on the LXD host leaves no marker behind. No new code is needed.
  
  - **A. Yes, tag next-release:** checked during that release's ladder by cancelling one smoke run on purpose and starting the next one. It costs one smoke run, which we'd run anyway.
  - **B. Wait:** it stays open until a cancel happens by chance.
  
  I recommend A, since it costs almost nothing.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 2 by hibiscus to jhf (check 3):
  **Next release?** whejy4: a cancelled fleet run's marker no longer blocks other candidates for 4 hours.
  
  The fix is on master (4717665, 2026-12-03), with self-tests that went red and then green. Only check 3 is open: one real cancelled fleet or smoke run on the LXD host leaves no marker behind. No new code is needed.
  
  - **A. Yes, tag next-release:** checked during that release's ladder by cancelling one smoke run on purpose and starting the next one. It costs one smoke run, which we'd run anyway.
  - **B. Wait:** it stays open until a cancel happens by chance.
  
  I recommend A, since it costs almost nothing.

## Notes


check 1: 4717665: lxd-admission-test marker of cancelled run 1 passed as finished -> not busy; red before fix 'FAIL: marker of a finished (cancelled) run blocked', green after
check 2: 4717665: same selftest, run 2 not passed (in progress) -> busy, message names marker and run
Check 3 needs a real cancelled fleet/smoke run on the LXD host; left open per coordinator (CI-only, no host access). Workflow drain step now asks gh run view for each foreign marker's run (real run 47050447969 reports completed/cancelled, the case from the incident).
landed 4717665 on master 2026-12-03: lxd-fleet: a cancelled run's marker no longer blocks other candidates (whejy4)
## History
- 2026-12-03T14:32 todo -> doing/active (take with ey4h3k)
- 2026-12-21T17:47 doing/active -> doing/asked (ask)
- 2026-12-22T14:19 answered asked (check 3), by hibiscus, for hibiscus (doing/asked -> doing/active):
  > **Next release?** whejy4: a cancelled fleet run's marker no longer blocks other candidates for 4 hours.
  >
  > The fix is on master (4717665, 2026-12-03), with self-tests that went red and then green. Only check 3 is open: one real cancelled fleet or smoke run on the LXD host leaves no marker behind. No new code is needed.
  >
  > - **A. Yes, tag next-release:** checked during that release's ladder by cancelling one smoke run on purpose and starting the next one. It costs one smoke run, which we'd run anyway.
  > - **B. Wait:** it stays open until a cancel happens by chance.
  >
  > I recommend A, since it costs almost nothing.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 answer 1 not delivered to kestrel: no jcode session named kestrel on this machine
- 2026-12-22T14:19 doing/active -> doing/asked (ask)
