---
id: hefxtb
title: "dev.sh selftests leave a 390 MB repo clone in scratch per run"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-05
updated: 2026-12-05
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
