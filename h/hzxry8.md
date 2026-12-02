---
id: hzxry8
title: "A person can stop a running import job at once"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzk"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T21:09"
---

## Goal
A user stops an import job at any stage with one action; it stops at once and is marked stopped.

## Purpose
Owner 2026-12-02: someone importing a million units who sees a huge mistake must be able to stop right now, not wait for it to finish.

## Principle
Stopping is immediate and final: the job's running task is interrupted (rolls back its current batch) and no further batch runs. What was already written stays; the person undoes it by reset or a new import. Before processing, stopping just ends the job with nothing written. The job page says the job was stopped, by whom, and how many rows it had processed.

## Details
import_job_state has no stopped/cancelled state today (waiting_for_upload ... processing_data, failed, finished). Worker tasks per job in worker.tasks. Related: ppy1eb (deleting a job while the worker processes it), the reset task (reset stops running jobs the same way).

## Depends on

## Acceptance
- [x] A test stops a job during analysis and one during processing: each ends in a stopped state, no task for it remains queued, and the rows processed before the stop stay while no later batch is written; red on master
- [x] The job list and the job page offer Stop on a running job and show stopped jobs with who stopped them and the processed count
- [x] Observed on a slot: a large import stopped mid-processing stops within seconds and the worker takes the next job

## Notes


Delegated 2026-12-02 19:33 to dromedary in statbus_a, after pprqev; reuse worker.stop_work_for_reset's way of ending a task's backend.
Red on master (before migration 20261202193851): test 455 fails at once, no stop exists (import_job has no stopped_by_user_id / import_job_stop; tmp/pprqev/RED-test-454-master.out, first numbered 454). Green: stopped during analysis -> stopped, 0 rows, 0 queued tasks, worker step ended; during processing -> stopped, imported_rows kept = legal units, no later batch after running the queue; before upload -> just stopped; stopping a stopped job refused; a regular user cannot stop another's job; next job finishes 200/200.
check 3: slot a: 120k-row brreg import stopped at processing_data 16000 rows via public.import_job_stop as an admin: returned in 0.13s, state stopped, stopped_by jorgen@veridit.no, 16000 rows kept; the queued 47034-row job started at once and finished 47034/47034, 0 failed import tasks (tmp/pprqev/hz-stop-result.txt, hz-after-stop.txt)
check 1: 54c3712b4 test 455: red on master (no stop exists, tmp/pprqev/RED-test-454-master.out); green: stopped in analysis (0 rows, 0 queued, worker step ended) and in processing (imported_rows kept = legal units, no later batch), before upload just stopped
check 2: 54c3712b4: job list menu Stop + Stopped filter + 'Stopped by <name>, <n> rows imported'; job page Stop import + same line; e2e import-job-stop 4/4 in Chromium and Firefox on slot a, screenshots tmp/pprqev/hzxry8-{list,page}-{chromium,firefox}.png
landed 54c3712 on master 2026-12-02: import: a person stops a running import job at once (hzxry8)
Reviewed by hibiscus 21:09: 54c3712b4 accepted. Caller identified by the role setting (PostgREST sets it to the user's email), owner or admin may stop; test 455 red/green; e2e Chromium+Firefox; slot a stop at 16000 rows in 0.13 s, next job finished. CI 54c3712b4 all success incl. Fast Tests.
## History
- 2026-12-02T19:32 todo -> doing/active (take with pprqev)
- 2026-12-02T21:09 doing/active -> done (done); was doing_since: 2026-12-02T19:32; doing_with: pprqev
