---
id: ae3nek
title: "PG suite on a branch finishes within its time limit"
state: "done"
type: feature
priority: ""
assignee: ["cow"]
labels: []
group: ""
rank: "zzzzzzzzzzzt"
created: 2026-12-04
updated: 2026-12-04
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-05T02:08"
---

## Goal
A PG suite run dispatched on a branch finishes all its steps, including the live-database tests, instead of hitting the 30-minute limit.

## Purpose
Agents now run the PG suite on GitHub instead of locally. On a branch there are no published images or seed, so Start services builds locally (11 min) and the job hit 30 min in Live-database tests: runs 47394996512 (04355a0bb) and mushroom's fe0806df6 run, while master takes about 16 min.

## Principle
Branch runs prove the same steps master runs; give the build-local path the time it needs (or reuse published images), keep master's limit tight.

## Details
fast-tests.yaml line ~313 'timeout-minutes: 30' on the pg_regress fast suite job; branch dispatch takes the workflow_dispatch build-local + FULL_REPLAY path. Step times branch vs master 7f27c23bd: Start services 11m vs 0m, suite 11m vs 9m, live-db cancelled at 4m vs 5m.

## Depends on

## Acceptance
- [x] A PG suite run dispatched on a branch completes the live-database tests step with success
- [x] Master's PG suite job keeps its 30-minute limit

## Notes


check 1: dispatched branch run 47452678073 (ae3nek-branch-timeout): Start services 11.9 min, Live-database tests success, job success in ~31 min; before: 47394996512, 47396421097 cancelled at 30 min in Live-database tests
landed d8d7b1d on master 2026-12-05: ci: fast-tests build-local runs get 50 minutes, published-image runs keep 30…
check 2: d8d7b1dc7 on master: timeout-minutes is 30 for workflow_run/push. Master run 47457158975 (workflow_run) succeeded under it. Go Test success
Reflection (open, 2026-12-05, cow): Nothing misled me. No Go test evaluates timeout-minutes, and a string check would be the absence-style test AGENTS.md rejects, so the proof is the real runs.
## History
- 2026-12-05T01:11 todo -> doing/active (take)
- 2026-12-05T02:08 doing/active -> doing/review (review: cow ticked the last own check)
- 2026-12-05T02:08 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-05T02:08 doing/review -> done (done); was doing_since: 2026-12-05T01:11; review_by: rabbit; review_since: 2026-12-05T02:08
