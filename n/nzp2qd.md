---
id: nzp2qd
title: "Cancel import only while a job runs; Reject records who"
state: "done"
type: feature
priority: ""
assignee: ["sunflower"]
labels: []
rank: "zzzzzzzzzzzy"
created: 2026-12-17
updated: 2026-12-17
model: "claude-opus-4"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-18T20:53"
---

## Goal
A job under review ends by Reject alone, Reject records who, and any final state releases jobs queued behind it.

## Purpose
Owner: Cancel is redundant while deciding the job's fate. bonehound found Reject records no user, and stopping a job under review may leave other imports blocked.

## Principle
One way to end a job at each stage. The database releases blocked jobs whatever ends the job, scripts included.

## Details
Follow-up to yr61ks (merged aa41c25ff). Page says Rejected by X with Clone. Branch feat/yr61ks-cancel-only-while-running in slot a, by bonehound. Shots go in tmp/yr61ks/shots-2/. Owner reviews before merge.

## Depends on

## Acceptance
- [x] e2e: a job waiting for review shows Reject and no Cancel import; a running job shows Cancel import; no Cancel after Reject or Approve
- [x] SQL test: reject records rejected_by_user_id; page shows Rejected by X
- [x] SQL test: stopping a job under review releases a job queued behind it (red first if it reproduces)
- [x] Owner approved screenshots in tmp/yr61ks/shots-2/
- [x] SQL test: a rejected job reaches finished (red first)
- [x] e2e import-review-approves-ok-rows asserts the yzga6e hold behaviour and passes
- [x] Deleting a job that holds others (waiting_for_review, or any state that blocks the queue) releases the jobs queued behind it, as every other end does; SQL test red then green (sunflower's repro: job A in review, job B blocked, A deleted, B stays in upload_completed)

## Notes


check 1: app/tests/e2e/import-review-no-cancel.spec.ts: red on master frontend (data-job-cancel count 1 under review, tmp/yr61ks/e2e-red.log), green on b8ae17396 with a MutationObserver showing no Cancel after Reject; running job shows Cancel import (import-job-cancel.spec.ts passes); approved/rejected hidden by canCancelImportJob unit test
check 2: test/sql/471 471.3: rejected_by = test.admin@statbus.org, COMMENT ON present; page shows 'Rejected by E2E Admin, time' with Clone (shots-2/03)
check 3: test/sql/471 471.2 red before (queued job stays upload_completed, tmp/yr61ks/test-471-red.out) and green after migration 20261217225018 (queued job finished, 5 rows)
Added by hibiscus 22:59: (5) a rejected job reaches finished; (6) e2e import-review-approves-ok-rows matches yzga6e hold behaviour
check 5: test/sql/471 471.3: rejected job state was 'rejected' in b8ae17396's expected (red), now 'finished' after the after-trigger enqueues rejected jobs (commit on branch)
check 4: Owner reviewed tmp/yr61ks/shots-2 on 2026-12-17 23:08: 'all the other screenshots look good apart from the pushbacks' (pushbacks were on vtz970, now tvmtk4)
check 6: e2e import-review-approves-ok-rows passes on slot a (1 passed, tmp/yr61ks/e2e-approves.log) asserting Warning analysed/hold; merged as e98ac75fb
landed 14e7ba7 on master 2026-12-17: import: Cancel import only while a job runs; Reject records who; any end of a…
landed c71d022 on master 2026-12-17: import: a rejected job is enqueued so it reaches finished (nzp2qd)
landed e98ac75 on master 2026-12-17: e2e: approve OK rows holds back the warning row as analysed/hold (yzga6e…
Reopened 2026-12-19: sunflower found that admin.import_job_state_change_after re-enqueues held jobs only on an UPDATE out of review, so a job DELETEd while waiting_for_review strands the queue (e2e timeouts on slot a; logs statbus_a tmp/gwn5mm/e2e-review-delete-{red,green}.log). e2e teardown fixed on master 7de2c568a (reject, then delete); the database fix is check 7.
landed 5c79728 on master 2026-12-18: import: deleting a job in review releases the jobs queued behind it (nzp2qd)
check 7: master 5c79728cf: admin.import_job_release_queued is the one release, called by import_job_state_change_after and a new AFTER DELETE trigger (job deleted in review). Test 477 red before (B stays upload_completed, statbus_a tmp/nzp2qd/test-477-red.log), green after (B finished, 5 imported). Fast suite 148 passed plus 461/471/472/473/477. Fast Tests 50423563126 success, Images/Push/Harness success; Go Test and app build were cancelled, superseded by later master pushes.
Reflection (open, 2026-12-18, sunflower): The instruction 'Kill processes by PID only' was clear, but I used pkill by name once. The e2e teardown's DELETE hid a DB gap that no instruction pointed at; measuring found it.
## History
- 2026-12-17T17:48 todo -> doing/active (take)
- 2026-12-17T18:09 doing/active -> doing/review (review: bonehound ticked the last own check)
- 2026-12-17T18:09 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_test
- 2026-12-17T18:15 doing/review -> done (done); was doing_since: 2026-12-17T17:48; review_by: rabbit; review_since: 2026-12-17T18:09
- 2026-12-18T19:56 done -> todo/ready (reopen); was done_at: 2026-12-17T18:15
- 2026-12-18T20:53 todo/ready -> doing/active (take)
- 2026-12-18T20:53 doing/active -> done (done); was doing_since: 2026-12-18T20:53
