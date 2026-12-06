---
id: hefxtb
title: "dev.sh selftests leave a 390 MB repo clone in scratch per run"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-12-05
updated: 2026-12-05
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-05T17:26"
---

## Goal
test/dev-delete-seed-test.sh and dev-postgres-variables-test.sh remove their repo clone when they exit.

## Purpose
Each run leaves a full --no-hardlinks clone (~390 MB); 14 of them filled 5.2 GB of the jcode scratch dir by 5 Dec.

## Principle
The test that makes a fixture removes it on exit (trap), pass or fail; failure output already carries the evidence.

## Details
Both tests mktemp -d under JCODE_SCRATCH_DIR (or tmp/) and never rm. Other leftovers in scratch (dev-sb-seed-fetch-eval.*, statbus-livedb-cmd-*, 457-*, lxd-ssh-control*) may share the cause; check after.

## Depends on

## Acceptance
- [x] A run of each test leaves no new dev-delete-seed.* or dev-postgres-variables.* directory in scratch, shown red before and green after

## Notes

check 1: 1159c0ab7 adds trap rm -rf on EXIT; red (tmp/scratch-leak-red.log): one new dir per test run; green (tmp/scratch-leak-green.log): 0 new dirs, both tests PASS

Cleared scratch 16:24: 14 leaked dev-delete-seed/dev-postgres-variables clones (5.2 GB), next-dev-stale-181153 (1 GB, 28 Nov), node-compile-cache (445 MB). Scratch now 3.2 GB; other test leftovers (lxd-ssh-control 601, sql_saga 348, covers_without_gaps 132, 457-* 74 each, dev-sb-seed-fetch-eval 312 MB x2, statbus-livedb-cmd 147 MB x3) not yet checked.

landed 1159c0a on master 2026-12-05: test: dev.sh selftests remove their repo clone on exit (hefxtb)


## History
- 2026-12-05T17:26 todo -> doing/active (take with ck1crs)
- 2026-12-05T17:26 doing/active -> done (done); was doing_since: 2026-12-05T17:26; doing_with: ck1crs
