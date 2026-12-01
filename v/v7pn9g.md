---
id: v7pn9g
title: "Test 401's expected output holds no timing-dependent status"
state: "doing"
type: bug
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-01
updated: 2026-12-01
doing_since: "2026-12-01T21:21"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
---

## Goal
Test 401 passes or fails on what the import produced, never on how fast the machine ran it.

## Purpose
Its expected output compares a proc_status column (GOOD/OK/SLOW from rows per second); on a loaded machine master and a correct change both fail it (2026-12-01: ES 788 s, SLOW), which hides real failures among false ones.

## Principle
Timings go to test/expected/performance, which is a reference and not compared; the expected output asserts rows, states and counts only.

## Details
test/sql/401_import_jobs_for_brreg_selection.sql prints a status table from import_rows_per_sec into the compared output (line ~359 of the expected file). The same query also feeds the .perf file, which can keep it. Same pattern may exist in 400; check.

## Depends on

## Acceptance
- [ ] 401's compared output has no column derived from elapsed time or rows per second, and 401 passes on a machine under load (load average above 20)

## Notes


## History
- 2026-12-01T21:21 todo -> doing/active (take)
