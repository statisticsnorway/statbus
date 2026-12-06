---
id: p5ygmf
title: "Tests leave fixtures in scratch: procurement 2 GB a run, lxd harness dirs"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-06
updated: 2026-12-06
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
- [ ] A run of dev-sb-procurement-test.sh and dev-run-bounded-test.sh leaves no new directory in scratch, red before and green after
- [ ] A run of each remaining named test leaves no new entry in scratch

## Notes
