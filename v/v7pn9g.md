---
id: v7pn9g
title: "Import speed tests 400 and 401 run in CI on a steady machine"
state: "done"
type: bug
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzuv"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T02:27"
done_release: "v2026.12.1"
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
- [x] A CI job in .github/workflows/fast-tests.yaml runs ./dev.sh test 400_import_benchmark 401_import_jobs_for_brreg_selection in a job of its own, in parallel with the fast suite job
- [x] The speed thresholds in test/sql/400_import_benchmark.sql and 401_import_jobs_for_brreg_selection.sql are set from at least three recorded CI runs (timings in Notes), and a later CI run, not one of those, passes them
- [x] A planted slowdown (pg_sleep in the import's process step on a branch) fails 400 and 401 in that CI job
- [x] The Fast Tests workflow run on master, from start to its last job's end, takes at most 5 minutes longer than the fast suite job in that same run (both timings from gh run view, recorded in Notes)

## Notes


22:40: delegated to worker whale in /Users/jhf/ssb/statbus_b (branch review/v7pn9g-import-speed-ci).


Run 46762808754: fast job failed in diagnostics self-test; its ruby order check flattened steps of all jobs, so the new job's Cleanup came first. Scoped it to jobs.fast-tests (same as its other check).
401 analytics task count 114 -> 100 (taken into expected in d7840914b) explained, tmp/journal.md 23:16: refresh batches 36 -> 17 from 81dd01eb8 (partial change sets sized units/(4*workers), STATBUS-623) and +5 quality tasks from 9d9d41e23 and cfd5fdeb7/bb956cfe4. Both intended; 401 had not been refreshed since 11-09 because CI does not run it, which this task changes.
CI run 46762808754 (dispatch, local image build): import job Start services 11.5 min (build; master's workflow_run path pulls instead). 400 ok 8.1 s. 401 FAILED 1159 s: LU 310 rows/s proc, ES 22 rows/s proc (local idle 448), analysis ~1300-1400 rows/s. Peak runner RAM 3.1 GB of 16 GB, db container 1.7 GiB: no memory risk. ES slowness under investigation (pg_stat_statements dump added).
Run 46768585659 (same commit + diag): import job 34 min; Start services ~11 min (dispatch builds images locally); seed FULL_REPLAY ~2 min; 400 8 s ok; 401 1166 s: import queue 1126 s (LU proc 15.7 s, ES proc 1088 s = 22 rows/s, analysis LU 3.7 s ES 18.3 s), analytics queue only 38 s. So the ES processing step is the whole cost and the failure: ES rated SLOW (<100 rows/s) vs expected OK; locally idle ES proc is 54 s. Reproducible across 2 runs (22.29 / 22.08 rows/s): a real CI-vs-local difference, not noise. Peak runner RAM 3.1 GB / 16 GB. Next: auto_explain of statements >2 s during 401 in CI.
Run 46774143070 (old base, auto_explain >2 s): slowest nested plans are temporal_merge into public.location (177.7 s, 121.4 s) and its source scans/lookups on location (SELECT FROM location t WHERE t.id = ANY(ARRAY(SELECT k.id FROM location k WHERE k.type ...)) 10-16 s each) for physical_location. Confirms the ES slowness was the location lookup fixed by 852404474 (98gg49).
Calibration run A 46778897399 (base c041259f2 = origin/master incl. 98gg49 fix, dispatch): all green. Run 00:26:27-00:53:13 (26.8 min); fast suite job 00:26:47-00:53:12 (26.4 min); import job 00:26:47-00:42:59 (16.2 min: Start services ~11 min local build, seed replay ~1.5 min, tests 239 s). 400: 8.1 s, phases ES proc 10.9 rows/s ana 11.2, LU proc 11.4 ana 16.3 (19/21 rows). 401: 140.5 s; LU ana 1475 proc 614 rows/s; ES ana 1407 proc 339 rows/s (70.8 s). Peak runner RAM 3.1 GB/16 GB, db 1.7 GiB. Import job finished 10 min before the fast job: wall-time cost 0.
Calibration B 46782842359 (pass): 400 8.6 s, phases ES proc 10.3 ana 10.2, LU proc 10.5 ana 15.7; 401 136.6 s, LU ana 1404 proc 617, ES ana 1433 proc 354 rows/s; import job 16.4 min. Calibration C 46782851798 (faster runner, ~2x): 400 4.3 s, ES proc 20.0 ana 20.3, LU proc 20.0 ana 30.9; 401 81.7 s, LU ana 2509 proc 1046, ES ana 2231 proc 618; 401 FAILED because LU proc crossed into GOOD (>=1000). The two-sided bands fail a fast runner as well as a slow one, so they cannot hold across GitHub runner variance (2x). Replacing them with one-sided floors per phase. Peak RAM all runs ~3.1 GB of 16 GB.
Thresholds (commit on review/v7pn9g-import-speed-ci): the old two-sided bands (OK/GOOD/SLOW) failed run C on a FAST runner (LU proc 1046 crossed into GOOD), so they are replaced by one-sided floors at about half the slowest of runs A/B/C: 401 LU proc >= 300, ES proc >= 170, analysis >= 700 rows/s (both phases); 400 proc and analysis >= 5 rows/s per phase. Verification run (not a calibration run): 46787250662. Planted slowdown (throwaway/v7pn9g-planted-slowdown, pg_sleep(2 s + 5 ms/row) per process batch in admin.import_job_process_batch via a throwaway migration): run 46787334911.
Verification run 46787250662 (after floors, not a calibration run): import job green; 400 7.3 s, 401 123.8 s, LU ana 1508 proc 737, ES ana 1509 proc 403 rows/s; import job 15 min (dispatch builds images). Red run 46787334911 (planted pg_sleep in admin.import_job_process_batch, branch throwaway/v7pn9g-planted-slowdown): import job FAILED, 400 not ok (proc ES 2.0 / LU 2.2 rows/s < 5: processing_meets_floor f), 401 not ok (LU proc 150 < 300, ES proc 132 < 170: f; analysis unaffected t). https://github.com/statisticsnorway/statbus/actions/runs/46787334911 . Throwaway branch deleted from origin. Fast-suite jobs on dispatch runs B/C/verify/red were cancelled at 30 min (timeout-minutes 30: dispatch path builds images ~10 min + FULL_REPLAY); the same happened on 46663655930 before this change, so the dispatch path's fast job timing is preexisting and unrelated. Landed 287af0ee3 on master; check 4 measured on its workflow_run (pulls images).
check 1: 287af0ee3: job import-speed (name 'import speed tests 400 and 401') in fast-tests.yaml runs ./dev.sh migrate-and-test 400_import_benchmark 401_import_jobs_for_brreg_selection, needs only classify, runs in parallel with pg_regress fast suite (both started 00:26:47 in run 46778897399)
check 2: Floors set from CI runs A 46778897399, B 46782842359, C 46782851798 (notes); later run 46787250662 passes them
check 3: Red run 46787334911: 400 and 401 both not ok on processing_meets_floor f under planted pg_sleep
landed a7badc8 on master 2026-12-02: ci: run import speed tests 400 and 401 in their own job beside the fast suite…
landed 287af0e on master 2026-12-02: test: import speed tests 400 and 401 check one-sided rows/s floors set from CI…
Master run 46792276277 for 287af0ee3 (workflow_run, pulled images + seed): success. Whole run 02:04:43-02:23:12 = 18.5 min; fast suite job 02:05:23-02:23:11 = 17.8 min; import speed job 02:05:05-02:07:42 = 2.6 min. Run exceeds the fast job by 0.7 min (<= 5).
check 4: Run 46792276277: run 18.5 min vs fast suite job 17.8 min, +0.7 min; import job 2.6 min
check 4: Run 46792276277 on master 287af0ee3 (workflow_run path, images pulled): whole run 02:04:43-02:23:12 = 18.5 min; fast suite job 02:05:23-02:23:11 = 17.8 min; import speed job 02:05:05-02:07:42 = 2.6 min, in parallel. The run takes 0.7 min more than the fast suite job, under the 5 min limit. All jobs success.
shipped in v2026.12.1 (a7badc8)
2026-12-02 12:34 (hibiscus, owner's request): limits tightened to 90% of the slowest CI runner (5ff848316). 10 green CI runs fall into three runner speeds; within the slowest (4 runs) rates vary 1-3%. 401 floors: LU proc 535, ES proc 300, analysis LU 1310 / ES 1235 rows/s. 400 now checks ms per job (4-6 rows each, so rows/s was fixed cost upside down): analysis <= 490 ms, processing <= 620 ms (slowest seen 443/560 ms, /0.9). Data: tmp/v7pn9g-floors/perjob.txt. Presented to the owner 12:05.
landed 5ff8483 on master 2026-12-02: test: import speed limits at 90% of the slowest CI runner; 400 states…
CI miss 2026-12-03, run 47125104986 (dd68fcede, workflow-only change): 401 LU analysis 1309.62 rows/s vs floor 1310 (3.76 s for 4924 rows); ES analysis 1244.59 vs 1235 also within 1%. Processing fine (LU 580.79 vs 535, ES 351.69 vs 300). This runner was ~10% slower than the slowest of the 10 runs the floors came from (floor = 90% of slowest). Later runs passed. Cause: a slower GitHub runner than the sample, not the code. Owner to decide: keep 90% (occasional red on slow runners) or widen analysis floors / sample more runs.
Owner 2026-12-05: keep the 90% floors and accept an occasional red run on a slow GitHub runner. He is considering running the speed tests on the LXD fleet host instead, as more predictable hardware.
## History
- 2026-12-01T21:21 todo -> doing/active (take)
- 2026-12-02T02:27 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-02T02:27 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T02:27 doing/review -> done (done); was doing_since: 2026-12-01T21:21; review_by: rabbit; review_since: 2026-12-02T02:27
- 2026-12-02T02:38 review 1 acknowledged by rabbit
