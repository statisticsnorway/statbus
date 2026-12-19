---
id: skvfnn
title: "Migrations and the worker take turns, so a migration triggers one recalculation"
state: "done"
type: feature
priority: ""
assignee: ["clover"]
labels: []
rank: "zzzzzzzzzzkj"
created: 2026-11-28
updated: 2026-11-28
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_a"
done_at: "2026-12-18T21:17"
---

## Goal
While ./sb migrate up runs, the worker starts no task, and the recalculations migrations request run once, after the last migration.

## Purpose
On the test slot (2026-11-27) the worker started a full recalculation between two migrations, computed it against a half-migrated schema, and a second full pass followed: about 75 min of derive instead of 40. The upgrade stops the worker container and so avoids it, but any migrate up on a slot or by hand does not.

## Principle
Reuse what exists: migrate up already holds an exclusive advisory lock on hashtext('migrate_up') for its whole run; the worker takes the same lock shared, so workers never block each other and Postgres queues an exclusive request ahead of new shared ones. The pause point is the task, the unit that commits: a migration waits only for the tasks already running, and a pipeline paused between tasks is durable rows (pending, waiting), as after an upgrade's stop. No timer: a paused worker waits on the lock itself and resumes the moment it is free, also after a migrate crash.

## Details
Worker: worker.process_tasks claims and runs one task at a time, each with its own COMMIT (p_batch_size 10 is only a loop bound). Before claiming a task it takes pg_try_advisory_lock_shared(hashtext('migrate_up')) and releases it after the task's commit; on false it stops claiming and returns. Not when called inside a transaction (v_inside_transaction: a migration's inline CALL worker.process_tasks(), as in 20260427124351, runs under migrate's own exclusive lock). The Crystal worker (cli/src/worker.cr process_tasks, DB.connect per call, so a session lock never outlives its call) then blocks on pg_advisory_lock_shared on a dedicated connection, releases it at once and wakes its queues. Migrations keep calling worker.enqueue_derive_statistical_unit_all(): with no worker running, every request merges into the one pending collect_changes (idx_tasks_collect_changes_dedup). A pipeline paused mid-way finishes after the migrations; a migration that changes what the derive computes requests a full pass, which runs after it, so the last pass is on the new schema. migrate up's wait message names the worker's running task. Measured: a waiting exclusive advisory lock makes a new pg_try_advisory_lock_shared return false (local db, 2026-11-28). Longest single task on Norway: flush staging up to 316 s.

## Depends on

## Acceptance
- [x] A test: while a task holds the shared lock, an exclusive request waits, no other task is claimed, and the exclusive lock is granted when that task commits
- [x] A test: two migrations that each request a full recalculation leave exactly one pending collect_changes, and the worker runs one full pass after migrate up ends
- [x] A migration's inline CALL worker.process_tasks() still processes its tasks
- [x] A paused worker resumes within a second of migrate up releasing its lock, and after migrate up is killed, with no timer
- [x] migrate up with no pending migrations takes no exclusive lock, so the upgrader's boot migrate on a running box does not wait for a task (test)
- [x] While it waits, migrate up prints every 30 s the running task and its elapsed time; Ctrl-C applies nothing and the worker continues
- [x] migrate up --now stops the worker, terminates its database sessions, migrates and starts it; the interrupted task reruns and completes (observed on a slot)
- [x] On a slot with the worker running, migrating across a migration that requests a recalculation runs one full pass, not two (observed)
- [x] Killing migrate up (SIGKILL to sb) leaves no migration running: the psql child running a migration ends with sb, or the worker does not resume while a statbus-migrate-sql backend is active; a test kills sb mid-migration and shows the worker waits until that migration's backend is gone, and no migration is committed without its db.migration row (red, then green)
- [x] migrate up --now terminates only backends that exist: no 'is not a PostgreSQL backend process' warning when the task's recorded worker backend has already ended

## Requests
- 2026-12-18T18:56 request 1 by jhf:
  Is this up to date? We are waiting for a release to complete this?
  resolved 2026-12-18T18:57 by hibiscus:
    Not waiting for a release: the code shipped in v2026.12.0 (7418512a2). Checks 4, 6, 7 and 8 are live observations on a slot with a running worker, left undone when worker-skvfnn's session ended on 2026-11-28. hibiscus took the task over and noted its status; a worker runs those four observations on slot d after tvmtk4 merges.

## Notes

Owner 2026-11-28: think through the bad cases. (1) Upgrade: unchanged, never waits: it stops the worker container and then the database, which ends any running task; its transaction rolls back and the worker's startup reset (reset_abandoned_processing_tasks, STATBUS-264) marks it interrupted and reruns it. (2) Gap found: migrate.Up takes the exclusive lock before counting pending (migrate.go:995), so the upgrader's boot migrate on a running box (0 pending) would wait for a running task; migrate up must take the exclusive lock only when migrations are pending (count without the lock, recount under it). (3) Manual migrate up waits by default and says every 30 s which task it waits for and for how long; Ctrl-C applies nothing and leaves the worker untouched; --now does what the upgrade does: stop the worker, terminate its remaining database sessions (a stopped client's backend keeps running its SQL, so pg_terminate_backend is needed), migrate, start the worker; the interrupted task reruns. (4) A stuck task is the --now case. (5) A crashed or killed migrate releases its lock with its connection; a hung migrate keeps the worker paused, which is right while the schema is half-changed.

check 1: test/sql/423 (dblink worker+migrate sessions): red tmp/test-skvfnn-423-red.out exclusive granted while task ran and 2nd task ran; green f8e132405: granted=f during task, 2nd task pending, granted at commit

check 2: 423.2: two enqueue_derive_statistical_unit_all under held exclusive lock -> one pending collect_changes, worker yields (yielded_to_migrate=true); red: worker started it (waiting). Post-migrate single full pass on a live worker left to check 8

check 3: 423.3: CALL worker.process_tasks() inside a transaction while exclusive held by another session completes its task

check 5: cli/internal/migrate/lock_wait_test.go TestUpWithNothingPendingTakesNoLock: red tmp/test-skvfnn-go-red.log (lock taken), green tmp/test-skvfnn-go-green.log

f8e132405 in statbus_a (not pushed). Check 4: Crystal wait_for_migrate_turn blocks on pg_advisory_lock_shared, no timer; type-checked only, not observed live. Check 6: wait message every 30 s unit-tested (TestLockWaitMessage*, TestReportLockWaitRepeatsUntilStopped); Ctrl-C not observed. Fast suite: 148 ok, 002 and 008 fail on sql_saga provenance_columns drift in the slot's db image, unrelated.


Landed dca356b0a-rebased as 7418512a2 on master (worker badger's f8e132405, reviewed by rabbit): migration re-timed 20261128152703 after wxf4zm's 20261128151642; test renumbered 424. Fast suite 147/147 in statbus before the rebase; after it 423 and 424 pass. Checks 7 (--now observed on a slot) and 8 (one pass with a live worker, observed) remain for rabbit.
landed 7418512 on master 2026-11-28: worker: migrations and the worker take turns on the migrate_up lock, so a…
landed 2cdea5a on master 2026-11-28: migrate: the lock-wait progress lines ignore a failed terminal write explicitly…
shipped in v2026.12.0 (7418512)
Status 2026-12-18 (owner request 1): not waiting for a release. The code shipped in v2026.12.0 (7418512a2, 2cdea5a). Checks 4, 6, 7 and 8 are live observations on a slot with a running worker (resume within a second after migrate up ends or is killed, the 30 s wait line and Ctrl-C, migrate up --now, one full pass instead of two). Nobody did them after worker-skvfnn's session ended on 2026-11-28. Next: a worker runs them on slot d once tvmtk4 is merged there, against current master.
check 4: Observed on slot d 2026-12-19 (/Users/jhf/ssb/statbus_d/tmp/skvfnn/journal.md, run1, run3). Normal: migrate ExclusiveLock granted 00:38:54.068 after task 989 committed 00:38:53.915; migrate 'ok (1 applied)' 00:38:55.024; worker 'Queue maintenance resumes' 00:38:55.058, task 990 started 00:38:55.068. Killed: SIGKILL to sb 00:43:52.099, worker resumes 00:43:52.106, next task 00:43:52.116. Blocking pg_advisory_lock_shared, no timer. Finding reported: the killed migrate's orphaned psql backend keeps running its migration after the lock is released.
check 6: Observed on slot d (/Users/jhf/ssb/statbus_d/tmp/skvfnn/journal.md, run1, run2): 'Waiting 30s for the migrate lock, held by: worker task skvfnn_sleep (task 989), running 34s...' at 00:38:13.510, 'Waiting 1m0s ... running 64s' at 00:38:43.465. SIGINT to waiting migrate up (pid 68004, SIGINT at default) 00:41:50: its lock request gone by 00:41:55, nothing applied (version unchanged), worker continued: task 997 started 2 ms after 996 completed, no wait.
check 7: Observed on slot d (/Users/jhf/ssb/statbus_d/tmp/skvfnn/journal.md, run4): migrate up --now with task 1000 (60 s) running: worker container stopped 00:47:10.49, '1 database sessions ended', migration applied 00:47:12-00:47:32, worker started 00:47:52, 'Reset 1 abandoned processing tasks to interrupted state', task 1000 rerun 00:47:52.565 and completed 00:48:52.572. Output also showed 'WARNING: PID 143336 is not a PostgreSQL backend process' (task backend already gone).
check 8: Observed on slot d (/Users/jhf/ssb/statbus_d/tmp/skvfnn/journal.md, run5): worker running, migrate up across two migrations that each call enqueue_derive_statistical_unit_all (second after 15 s): one collect_changes (1004) created 00:49:43.646, started 00:49:58.811 after migrate ended 00:49:58.763; new tasks: 1 collect_changes, 1 derive_units_phase, 1 derive_statistical_unit, 1 derive_reports_phase: one pass.
clover 2026-12-19: checks 4, 6, 7, 8 observed live on slot d (tmp/skvfnn/journal.md in statbus_d). Defect found (checks 9, 10): SIGKILL to sb frees the migrate_up lock (its own connection) but orphans the psql child (ppid 1) whose backend keeps running the migration; the worker resumes beside an open migration transaction (run3b, run3c). A kill during the final END could commit a migration db.migration never records. --now warns 'PID is not a PostgreSQL backend process' for an already-ended worker backend.
check 9: 8fefd4890: each migration's psql session holds hashtext('migrate_sql') for its life; worker.process_tasks (migration 20261219005600) and worker.cr wait on it. test/migrate-killed-worker-waits-test.sh SIGKILLs sb mid-migration: red, worker started 00:55:13.33 while the session ran to 00:55:28.30; green, task started 00:57:12.27 when the session ended 00:57:12.34 (sampling 0.2 s). SQL 424.5 red (task completed, yielded false) then green (pending, yielded true). Fast suite 148/148. Logs: statbus_d/tmp/skvfnn/check9-*.log, 424-*.log. Unchanged, reported: db.migration's row is written by a separate psql after the migration commits, so a kill between them leaves a committed, unrecorded migration.
check 10: 8fefd4890: --now sets client_min_messages=error and counts only pg_terminate_backend true results. now_terminate_test.go reads pg_stat_activity in a tx, lets the 'worker' session end, then runs the SQL: red reported 1 ended with 'PID 147606 is not a PostgreSQL backend process'; green 0 ended, no messages. Logs: tmp/skvfnn/check10-*.log
landed 8fefd48 on master 2026-12-18: migrate: a killed ./sb migrate up holds the worker until its migration's session…
landed 97fcae7 on master 2026-12-18: migrate: runPsqlFile's stdin type is inferred (ST1023, skvfnn)
check 10: 8fefd4890+97fcae7a5: --now sets client_min_messages=error and counts only pg_terminate_backend true. now_terminate_test.go: red reported 1 ended with 'PID 147606 is not a PostgreSQL backend process'; green 0 ended, no messages (statbus_d/tmp/skvfnn/check10-*.log). CI on 97fcae7a5: Go Test, Images, Fast Tests success; Browser Specs fail with the same specs as on parent 67d48186e (pre-existing, w3ypj2's new job).
Not fixed, separate window: db.migration's row is INSERTed by a separate psql run after the migration's psql commits (runUp), so a kill in between leaves a committed, unrecorded migration. 370 of 546 migration files commit more than once, so recording in the same transaction is not generally possible.
Jørgen H. Fjeld set state todo here at 2026-12-18T21:17:52-05:00 (commit 452009a08db3 "hug task set skvfnn"); the board had done; kept done
Jørgen H. Fjeld set stage ready here at 2026-12-18T21:17:52-05:00 (commit 452009a08db3 "hug task set skvfnn"); the board had (nothing); kept (nothing)
Reopened by hibiscus 2026-12-19: check 9 also requires 'no migration is committed without its db.migration row', which clover found does not hold. The row is written by a separate psql run after the migration commits, so a kill between the two leaves a committed but unrecorded migration that the next migrate up would run again. That part of check 9 is still open.
landed 7109d0e on master 2026-12-18: migrate: a migration's db.migration row commits in the migration's own…
Ledger part of check 9 (hibiscus reopened 2026-12-19): 7109d0e20 + cf77a7085. Red: test/migrate-killed-after-commit-test.sh SIGKILLs sb at the after-commit seam: table committed, 0 db.migration rows, next migrate up re-ran it and failed 'relation already exists' (statbus_d/tmp/skvfnn/ledger-red.log). Fix: the INSERT (up) / DELETE (down, redo) goes before the COMMIT closing the file's last transaction; no-transaction files are wrapped; psql-aware scan (sqlscan.go). 537/547 up files are one transaction, 6 none (wrapped), 3 released files commit an enum value/session setting first, each safe to rerun (ledger_test.go); a new non-fitting migration is refused (lastLedgerSeparateVersion). Green: table and row both, hash matches, next migrate up 0 pending; session ended before COMMIT leaves neither (ledger-green.log). Full replay into seed: 546 rows, all hashes = files incl. 20260426220000. down/up/redo checked. Fast suite 148/148; Go tests and golangci clean. Arcs (run 50440836846 at cf77a708): after-commit-before-recorded-kill, postswap-after-commit-kill, postswap-mid-tx-kill all PASS. The after-commit arcs now assert V and its row committed together at the stall; recovery still rolls back because B's second migration is pending (first run 50437041416 showed this). CI on cf77a708: Go Test, Images, Fast Tests, app build, Smoke, Arc Harness success.
check 9: All parts hold: worker waits for a killed migration's session (8fefd4890, red/green), and a migration commits with its db.migration row (7109d0e20, cf77a7085, red/green, arcs 50440836846 PASS). Details in notes.
Reflection (open, 2026-12-18, clover): The instruction 'Read how migrate runs a file' would have saved a step: my first file count used grep for END/COMMIT and was wrong (plpgsql bodies); a psql-aware scan was needed. Also the arc docs said ladder commit runs need --ref at TO, but not that master moving forces a pinned branch.
landed cf77a70 on master 2026-12-18: test: after-commit arcs assert V commits with its db.migration row, recovery…
## History
- 2026-11-28T16:12 todo -> doing/active (take)
- 2026-11-28T19:53 doing/active -> doing/waiting (wait)
- 2026-12-18T18:56 request 1 by jhf
- 2026-12-18T18:56 request 1 not delivered to worker-skvfnn: no jcode session named worker-skvfnn on this machine
- 2026-12-18T18:56 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T18:56 request 1 acknowledged by hibiscus
- 2026-12-18T18:57 request 1 in progress by hibiscus: hug task note skvfnn "Status 2026-12-18 (owner request 1): not waiting for a release. The code shipped in v2026.12.0 (7418512a2, 2cdea5a). Ch…"
- 2026-12-18T18:57 resolved request 1 by hibiscus
- 2026-12-18T21:17 doing/waiting -> done (done); was doing_since: 2026-11-28T16:12; waiting_asked_by: rabbit; waiting_on: checks 7, 8: observed on a slot with a live worker; waiting_since: 2026-11-28T19:53
- 2026-12-18T21:17 doing/waiting -> todo/ready (give back; was assignee: hibiscus); was doing_since: 2026-11-28T16:12; waiting_asked_by: rabbit; waiting_on: checks 7, 8: observed on a slot with a live worker; waiting_since: 2026-11-28T19:53
