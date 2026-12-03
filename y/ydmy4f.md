---
id: ydmy4f
title: "Test 356 sometimes takes 100x its normal time, cancelling Fast Tests"
state: "done"
type: bug
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzx9"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T06:45"
done_release: "v2026.12.1"
---

## Goal
Test 356 (full refresh batch size) finishes in its normal 6-9 s every run, so Fast Tests stays within its 30-minute job limit.

## Purpose
On 2026-12-02 the Fast Tests run for v2026.12.1-rc.01 (46797421522) hit its 30-minute job timeout and was cancelled: 356 alone took 987 s, where master's run of the same commit took 9 s. Local logs show the same outlier: 36 runs of 356 range 6.2-13.8 s except four at 366-987 s (tmp/68sey5/fast.log, tmp/50bwaz-fast.log, tmp/50bwaz-fast3.log).

## Principle
Find the cause and fix it; a slow run is a real plan or locking defect until shown otherwise, never retried away or given a longer timeout.

## Details
test/sql/356_statbus_614_full_refresh_batch_size.sql builds 3000 enterprises + 3000 legal units, runs analytics, then a full recalculation and a timeline_enterprise_refresh of the whole batch. Cause and fix in Notes; landed c362843e1 (migration 20261202051121).

## Depends on

## Acceptance
- [x] The cause of the slow 356 runs is shown by pg_stat_activity and pg_stat_user_tables samples taken during a slow 356 in the fast suite (tmp/ydmy4f/suite.sh, samples.log), quoted in Notes
- [x] After the fix, FORCE=1 ./dev.sh test fast run three times in a row (tmp/ydmy4f/suite/fast-*.log) shows 356, 357 and 358 each under 30 s in every run

## Notes


hibiscus 04:13: 30 isolated runs of 356 on fresh template clones, load 15-19: all 6-7 s (tmp/ydmy4f/times.log), so 356 alone is not slow. In the three slow local suites 357 and 358 were slow too (357: 506-515 s vs 13 s; 358: 103-109 s vs 9 s), all in the shared fast-suite DB after 354/355, so the cause is the shared DB's state built by earlier tests (dead tuples, missing analyze, or a session-level setting), not 356's own SQL. Now running the fast suite with 5 s samples of activity, dead tuples and autovacuum from 355 on (tmp/ydmy4f/suite.sh).
Reproduced 04:58: in the live suite 356 took 623 s and 357 448 s (tmp/ydmy4f/suite/fast.log); the shared DB then had reltuples 0 with relpages > 0 on enterprise (135), legal_unit (225), timepoints (211), timeline_enterprise (502), timeline_legal_unit (488), statistical_unit (1636): stats saying empty over tables earlier tests filled and rolled back. Planting that on a fresh clone (tmp/ydmy4f/poison.sql: load, analytics, ROLLBACK, ANALYZE) makes 356 take 634 s instead of 7 s. During the slow run the time is in CALL public.timeline_enterprise_refresh('{[1,3001)}'), the partial path, with no lock wait (wait_event empty); an autovacuum of public.enterprise sat on BufferPin meanwhile.
Cause shown 05:10 (auto_explain, log_analyze, on planted stats; plan in tmp/ydmy4f/slow_plan.txt): timeline_enterprise_refresh's partial path, INSERT INTO public.timeline_enterprise, 311.6 s. public.enterprise was estimated at rows=1 (reltuples 0 over 23 pages), so the planner put 'Index Scan using enterprise_pkey on enterprise en' (actual rows=3000) on the inner side of a Nested Loop with loops=3000: 9,000,000 index searches into timesegments_filtered and 9,000,000 of each LATERAL primary-unit lookup, 'Rows Removed by Join Filter: 8997000'. The function already materializes and ANALYZEs the batch's timesegments for the same reason (STATBUS-614), but still joined public.enterprise directly. Prototype (tmp/ydmy4f/sf/proto.sql): materialize the batch's enterprises into pg_temp.enterprise_filtered with a unique index and ANALYZE, and join that: 356 on the same planted stats 7 s (was 634 s), output identical.
check 1: Samples during the slow fast-suite 356 (623 s) at 04:32-04:46, shared DB test_shared_17919 (tmp/ydmy4f/suite run 1): the backend sat in CALL public.timeline_enterprise_refresh('{[1,3001)}') with no wait_event (no lock); pg_stat_user_tables/pg_class showed public.enterprise reltuples 0 over 135 pages (and legal_unit, timepoints, timeline_* likewise), from earlier tests' rolled-back loads followed by ANALYZE. auto_explain on the same shape (tmp/ydmy4f/slow_plan.txt): Index Scan on enterprise estimated rows=1, actual 3000, inner side of a Nested Loop with loops=3000: 9,000,000 index searches, 'Rows Removed by Join Filter: 8997000', 311.6 s.
check 2: With migration 20261202051121, FORCE=1 ./dev.sh test fast three times in a row (tmp/ydmy4f/suite/fast-1..3.log, summary.txt): 356 6.2/6.0/6.3 s, 357 10.5/9.4/10.2 s, 358 7.2/6.8/6.8 s (before: 366-987, 448-515, 103-109 s). The only not-ok in those runs was 356 itself against its old expected file (its test gained the enterprise_rows_read column), blessed after; 356 alone then ok.
landed c362843e1 on master 2026-12-02 06:11.
CI on c362843e1: Fast Tests success (incl. 356 in the shared suite), Go Test, app build & lint, Harness Selftest success; Images failed on an Ubuntu ports mirror fetch in the arm64 db build (Failed to fetch ports.ubuntu.com ... Packages.gz) and passed on rerun 46822710162.
shipped in v2026.12.1 (c362843)
## History
- 2026-12-02T04:08 todo -> doing/active (take)
- 2026-12-02T06:06 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-02T06:06 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T06:06 review 1 acknowledged by rabbit
- 2026-12-02T06:45 doing/review -> done (done); was doing_since: 2026-12-02T04:08; review_by: rabbit; review_since: 2026-12-02T06:06
