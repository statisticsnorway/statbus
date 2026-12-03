---
id: yebzac
title: "Parallel SQL tests race on ALTER ROLE in setup"
state: "done"
type: feature
priority: ""
assignee: ["mizaru"]
labels: []
group: ""
rank: "zzzzzzzzzzzk"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "held-back"
worktree: "/Users/jhf/ssb/statbus_e"
done_at: "2026-12-03T10:52"
---

## Goal
./dev.sh test fast never fails with 'tuple concurrently updated' from test/setup.sql run by parallel tests.

## Purpose
122_crash_recovery failed once in a fast run (mizaru, 2026-12-03, yzga6e) on setup.sql ALTER ROLE and passed alone; an intermittent suite failure hides real ones and trains people to rerun.

## Principle
Diagnose, never dismiss as flaky: reproduce the race, find the concurrent writers of pg_authid, fix the cause (serialize or make setup idempotent without catalog writes) rather than retrying.

## Details
Error: tuple concurrently updated, from ALTER ROLE in test/setup.sql under parallel ./dev.sh test fast. Log in ~/ssb/statbus_e/tmp (mizaru).

## Depends on

## Acceptance
- [x] A reproduction (looped parallel runs) shows the failure before the fix and none in the same loop after

## Notes


check 1: tmp/yebzac-repro.sh 20 16 (16 clones run setup.sql at once): before fix 20/20 iterations with 'tuple concurrently updated' (tmp/yebzac-red.log); after 0/20 and 0/40 (tmp/yebzac-green.log). Fast suite 148/148. Pushed 7be65a6d70.
landed 7be65a6 on master 2026-12-03: auth: user role writes wait for each other across databases (yebzac)
## History
- 2026-12-03T10:37 todo -> doing/active (take)
- 2026-12-03T10:52 doing/active -> doing/review (review: mizaru ticked the last own check)
- 2026-12-03T10:52 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-03T10:52 doing/review -> done (done); was doing_since: 2026-12-03T10:37; review_by: rabbit; review_since: 2026-12-03T10:52
