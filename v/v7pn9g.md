---
id: v7pn9g
title: "Import speed tests 400 and 401 run in CI on a steady machine"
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
Tests 400 and 401 run in CI beside the fast tests, and a real import slowdown fails them there.

## Purpose
Their speed ratings are the only check on import speed, but CI skips every 4xx test and this machine's load swings from idle to 30, so tonight 401 failed on load (ES 30 rows/s) with nothing wrong (2026-12-01).

## Principle
Keep the speed checks; give them a steady machine: a separate CI job, parallel to the fast tests, with thresholds set from measured CI runs. Speed checks are not removed or loosened to pass a loaded local run.

## Details
Owner decision 2026-12-01 21:58: run 400 and 401 in CI as their own job, concurrent with Fast Tests so total time hardly grows. Fast Tests takes 12-19 min (runs of 2026-12-01). 400 runs 7 s locally; 401 about 15 min under load, idle baseline LU 10 s + ES 70 s plus analytics. 401 was OOM-killed before qka70x; the ubuntu-24.04 runner has 16 GB, measure memory. The uncommitted split moving the rating to .perf (21:22) is withdrawn.

## Depends on

## Acceptance
- [ ] 401's compared output has no column derived from elapsed time or rows per second, and 401 passes on a machine under load (load average above 20)

## Notes


## History
- 2026-12-01T21:21 todo -> doing/active (take)
