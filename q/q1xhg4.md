---
id: q1xhg4
title: "Review approves OK rows only, or OK and warning rows"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzc"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T20:32"
---

## Goal
A job in review offers 'Approve OK rows' and 'Approve OK and warning rows', each with its row count, beside Reject.

## Purpose
Owner 2026-12-02: when reviewing, a person must choose which set goes in; today Approve takes every row without an error, so rows with warnings (a value left empty: a missing region, an unknown code) go in whether or not the person wants them.

## Principle
The person decides which rows are processed. 'Approve OK and warning rows' is today's Approve. 'Approve OK rows' processes only rows with neither error nor warning; rows with warnings are skipped (action skip), counted and listed as skipped with their warnings, so they can be fixed and loaded again. Rows with errors never go in. Each button shows how many rows it processes. Same choice on the job list and the job's data page.

## Details
import_data_state: pending, analysing, analysed, processing, processed, error; import_row_action_type: use, skip. Approve today sets import_job.state = 'approved' (app/src/app/import/jobs/page.tsx handleApproveReject, app/src/app/import/jobs/[jobSlug]/data/page.tsx Approve/Reject bar). The choice must be recorded on the job (who chose which) and reach processing in SQL. b06srr (warnings counted on error rows, combined filters) is related.

## Depends on

## Acceptance
- [x] A SQL test: a job with OK, warning and error rows approved as 'OK rows' processes only the OK rows and marks the warning rows skipped; approved as 'OK and warning rows' it processes both; red before, green after
- [x] The job list and the data page show both buttons with their row counts, and the job records which was chosen; checked in Chromium and Firefox
- [x] A job approved as 'OK rows' shows its skipped warning rows with their warnings, and they can be downloaded to fix and load again

## Notes


Delegated 2026-12-02 19:26 to a worker in ~/ssb/statbus (local slot, local.statbus.org; freed by flamingo).
Decision (hibiscus 19:27, on poodle's question): rows held back by 'Approve OK rows' get a new import_data_state 'skipped' (action skip, errors empty, warnings kept), not 'error', so error_count and the Errors filter keep meaning real errors. Rows analysis already skips keep today's behaviour. import_job.approved_rows ('ok','ok_and_warning'), approved_by_user_id, a held-back row count; data page filter 'Held back' with download. Counts: OK rows = action use with no warnings; OK and warning rows = action use.
Decision revised (hibiscus 19:29, owner: fit the existing design): no new state. Every row that does not go in already ends action='skip', state='error', also with no error JSON (analysis: WHEN ru.action = 'skip' THEN 'error', e.g. rows update_only or insert_only leaves out). Held-back warning rows follow that: action skip, state error, errors empty, warnings kept. error_count counts state='error' (import_job_process analysis completion), so those skip rows already count there today.
3427ec64e (claude-opus-5-5): migration 20261202192742 adds import_job.approved_rows (import_job_approved_rows ok|ok_and_warning), approved_by_user_id (set by state_change_before from auth.uid()), held_back_warning_row_count; import_job_process 'approved' holds back analysed use-rows with warnings as action=skip,state=error (no new state, per hibiscus). App: two approve buttons with counts on job list menu and data page; data page 'held back' filter + download filter=held_back. Logs tmp/q1xhg4-*.
check 1: test/sql/453: red on master (tmp/q1xhg4-test-453-red.log: column approved_rows does not exist); green after (tmp/q1xhg4-test-453-green.log): OK-rows job imports C01 only, W01 action skip/state error/warnings kept, held_back=1, pct 100; OK-and-warning job imports C01+W01; E01 error in both. 347/426/438/452 green; fast: only 002/015/016 snapshots, updated.
check 2: e2e app/tests/e2e/import-review-approves-ok-rows.spec.ts passes in Chromium (tmp/q1xhg4-e2e-chromium.log) and Firefox (tmp/q1xhg4-e2e-firefox.log): job list menu shows 'Approve OK rows (1)' / 'Approve OK and warning rows (2)', data page shows both beside Reject; job records approved_rows=ok, approved_by=e2e.admin.
check 3: Same e2e: after 'Approve OK rows', data page '1 held back' filter shows only the warning row with its 'missing' warning; /api/import/download?filter=held_back CSV contains only that row.
landed 3427ec6 on master 2026-12-02: import: review approves OK rows only, or OK and warning rows (q1xhg4)
Reviewed by hibiscus 20:11: 3427ec64e accepted (test reads the owner's decision: OK rows only holds W01 back as skip/error with warnings and no error; held_back count; approved_by). CI 3427ec64e success. Test number collides with 453_reset_stops_the_workers_running_work (pprqev); poodle renumbers to 457, then done.
## History
- 2026-12-02T19:25 todo -> doing/active (take with pprqev)
- 2026-12-02T20:32 doing/active -> done (done); was doing_since: 2026-12-02T19:25; doing_with: pprqev
