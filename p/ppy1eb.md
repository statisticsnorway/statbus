---
id: ppy1eb
title: "Deleting an import job while the worker processes it deadlocks"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzzq"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-5-5"
branch: "review/import-columns"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-01T23:58"
done_release: "v2026.12.1"
---

## Goal
Deleting an import job in any state, even mid-analysis or processing, succeeds or waits and never fails with deadlock 40P01.

## Purpose
A user who deletes a running job gets a 500, and the e2e specs that delete their jobs after upload fail at random (4 times on 2026-12-01).

## Principle
Fix the lock order at its cause; no retries around the DELETE and no waits in the specs.

## Details
PostgREST 40P01: DELETE import_job row-locks the job, then trigger admin.import_job_cleanup DROPs upload/data tables (AccessExclusive); worker.process_tasks(import) holds a lock on the job's table and waits for the job row. Evidence tmp/journal.md 2026-12-01 18:59; spec app/tests/e2e/import-upload-states-file-columns.spec.ts cleanup at line 72.

## Depends on

## Acceptance
- [x] A SQL test with two sessions deletes a job while its batch runs, red first with 40P01, green after
- [x] The e2e import-upload specs pass 5 runs in a row

## Notes


check 1: test 444 (17307c4fc): red before the fix with 'deadlock detected' on DROP TABLE import_444_upload (tmp/ppy1eb/444-red.out), green after, 5/5 + 3/3 runs
check 2: after 17307c4fc: npx playwright test import-upload 5 runs in a row, 5 passed each (tmp/ppy1eb/e2e-5runs.log); PostgREST log 0 × 40P01 in those runs
Cause and correction of my earlier 'overlap' reading: tmp/journal.md 2026-12-01 18:59. Fix ships on review/import-columns with dbmsxy (migration 20261201190509).
Landed on master in 96c1526f7 (rebased; fix migration renumbered 20261201231006).
landed 05c7aa5 on master 2026-12-01: db: an import job's worker step locks the job row before its tables; deleting a…
shipped in v2026.12.1 (05c7aa5)
## History
- 2026-12-01T19:00 todo -> doing/active (take with dbmsxy)
- 2026-12-01T23:58 doing/active -> done (done); was doing_since: 2026-12-01T19:00; doing_with: dbmsxy
