---
id: p5ygmf
title: "Tests leave fixtures in scratch: procurement 2 GB a run, lxd harness dirs"
state: "todo"
type: feature
priority: ""
assignee: []
labels: ["half-done"]
rank: "00000000002c"
created: 2026-12-06
updated: 2026-12-06
stage: "design"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
design_question: "**Next release?** p5ygmf: tests leave files in scratch.\n\nCheck 1 is on master (the procurement test's 2 GB per run is fixed). Check 2 covers the tests that still leave their temporary files:\n- lxd-backend's ssh-control and ssh-shim folders;\n- app-build.test.ts;\n- demo-publication;\n- stop-running-jobs;\n- livedbtest's TestPinned.\n\nThe options:\n- **A. Yes, tag next-release:** add an exit cleanup to each, shown by a count before and after. It is test hygiene, with no product change.\n- **B. Wait:** scratch grows until someone clears it by hand.\n\nI recommend A. It is small and keeps the machine's disk free while you travel."
design_for: "jhf"
design_since: "2026-12-22T14:19"
design_asked_by: "hibiscus"
---

## Goal
Every test removes the temp files it makes when it exits, so ~/ssb/.jcode/scratch only holds live work.

## Purpose
Scratch reached 3.2 GB on 6 Dec after hefxtb; dev-sb-procurement-test.sh alone leaves ~2 GB (5 repo clones) per run.

## Principle
The test that creates a fixture removes it on exit (trap / afterAll / t.TempDir), pass or fail.

## Details
Fixed here: test/dev-sb-procurement-test.sh, test/dev-run-bounded-test.sh. Still leaking (counts in scratch 6 Dec): lxd-backend.sh lxd-ssh-control-* (601) and lxd-ssh-shim-* (89); app/src/lib/app-build.test.ts 457-* mkdtempSync (11 per run, 71 runs); lxd-demo-publication-test.sh demo-publication.*; lxd-stop-running-jobs-test.sh stop-running-jobs-*; cli/internal/livedbtest TestPinnedGoCachesSurviveAMovedHome_* (one per run); sql_saga-*/covers_without_gaps-* (sql_saga repo, not StatBus).

## Depends on

## Acceptance
- [x] A run of dev-sb-procurement-test.sh and dev-run-bounded-test.sh leaves no new directory in scratch, red before and green after
- [ ] A run of each remaining named test leaves no new entry in scratch

## Questions
- 2026-12-21T17:48 question 1 by hibiscus to jhf (check 2):
  **Next release?** p5ygmf: tests leave files in scratch.
  
  Check 1 is on master (the procurement test's 2 GB per run is fixed). Check 2 covers the tests that still leave their temporary files:
  - lxd-backend's ssh-control and ssh-shim folders;
  - app-build.test.ts;
  - demo-publication;
  - stop-running-jobs;
  - livedbtest's TestPinned.
  
  The options:
  - **A. Yes, tag next-release:** add an exit cleanup to each, shown by a count before and after. It is test hygiene, with no product change.
  - **B. Wait:** scratch grows until someone clears it by hand.
  
  I recommend A. It is small and keeps the machine's disk free while you travel.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 2 by hibiscus to jhf (check 2):
  **Next release?** p5ygmf: tests leave files in scratch.
  
  Check 1 is on master (the procurement test's 2 GB per run is fixed). Check 2 covers the tests that still leave their temporary files:
  - lxd-backend's ssh-control and ssh-shim folders;
  - app-build.test.ts;
  - demo-publication;
  - stop-running-jobs;
  - livedbtest's TestPinned.
  
  The options:
  - **A. Yes, tag next-release:** add an exit cleanup to each, shown by a count before and after. It is test hygiene, with no product change.
  - **B. Wait:** scratch grows until someone clears it by hand.
  
  I recommend A. It is small and keeps the machine's disk free while you travel.

## Notes


check 1: 639b8ed7d: EXIT trap; red tmp/leak2-red.log 6 dirs/2.0 GB, green tmp/leak2-green.log 0 dirs, PASS 7+1 both
6 Dec 15:27: scratch cleared 3.2 GB -> 42 MB (kept saga_master sql_saga worktree, VS Code/MCP sockets). statbus-livedb-upgrade/-cmd leftovers (1.3 GB, Oct-Nov) held read-only Go module caches; master's livedbtest now pins GOMODCACHE (3k0ne3), none newer than Nov.
landed 639b8ed on master 2026-12-06: test: dev-sb procurement and run_bounded tests remove their fixtures on exit…
Where it stands: check 1 landed in 639b8ed7d. Check 2 lists the remaining leakers (lxd-backend ssh-control and shim dirs, 457-* from app-build.test.ts, demo-publication, stop-running-jobs, livedbtest TestPinned); queued for the owner's go (item 11).
where it stands: 1dyrs9 and ap7ydw remain (queue item 11), waiting on the owner's go.
Back to todo: queued (item 11, with 1dyrs9 and ap7ydw), not in active work.
Parked (hibiscus): piglet's session ended before starting; master harness defects come first.
## History
- 2026-12-06T16:29 todo -> doing/active (take with ck1crs)
- 2026-12-17T16:36 doing/active -> todo/ready (give back; was assignee: hibiscus); was doing_since: 2026-12-06T16:29; doing_with: ck1crs
- 2026-12-21T17:48 todo/ready -> todo/design (ask)
- 2026-12-22T14:19 answered design (check 2), by hibiscus, for hibiscus (todo/design -> todo/ready):
  > **Next release?** p5ygmf: tests leave files in scratch.
  >
  > Check 1 is on master (the procurement test's 2 GB per run is fixed). Check 2 covers the tests that still leave their temporary files:
  > - lxd-backend's ssh-control and ssh-shim folders;
  > - app-build.test.ts;
  > - demo-publication;
  > - stop-running-jobs;
  > - livedbtest's TestPinned.
  >
  > The options:
  > - **A. Yes, tag next-release:** add an exit cleanup to each, shown by a count before and after. It is test hygiene, with no product change.
  > - **B. Wait:** scratch grows until someone clears it by hand.
  >
  > I recommend A. It is small and keeps the machine's disk free while you travel.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 todo/ready -> todo/design (ask)
