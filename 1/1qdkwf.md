---
id: 1qdkwf
title: "k8s: db stops by SIGKILL after 120 s; the server stops it with SIGINT"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzzo"
created: 2026-12-16
updated: 2026-12-16
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-17T11:50"
---

## Goal
On Kubernetes the db stops with a fast shutdown within seconds, as a server's compose stop does, never by SIGKILL

## Purpose
Every rollback on k8s waits 2 minutes and then kills postgres, so the next start runs crash recovery: not the server's semantics and slower for the operator

## Principle
One stop signal from the image for both runtimes; no k8s-only hook

## Details
Seen 2026-12-16 on both k8s boxes during rollbacks: "switch app worker rest db off: db: 1 pod(s) still running" for 2 min (argo 16:58:43-17:00:44, flux 17:08:36-17:10:37 and 17:12:4x-17:14:43), i.e. db's terminationGracePeriodSeconds 120, then SIGKILL. argo's next db start logged "database system was not properly shut down; automatic recovery in progress" (17:01:00). The forward path's stop took 3 s (the upgrader disconnects first).
Why: Kubernetes stops the container with the image's stop signal, SIGTERM by default; for postgres SIGTERM is smart shutdown, which waits for every session to end. A server's compose sets stop_signal: SIGINT (fast shutdown: ends sessions, checkpoints, exits) in postgres/docker-compose.yml. postgres/Dockerfile sets no STOPSIGNAL, so k8s gets smart shutdown and a session left open (likely one from the deleted upgrader pod, or the rollback's own) holds it until SIGKILL.
Fix direction: STOPSIGNAL SIGINT in postgres/Dockerfile, so both runtimes stop the db the same way from the image (the compose stop_signal then states the same); the db image comes from master.

## Depends on

## Acceptance
- [x] A k8s rollback's 'switch db off' completes in seconds and the next db start logs no 'not properly shut down'
- [x] A test red before and green after (db stop with an open session: fast shutdown, no SIGKILL)

## Notes


check 2: test/db-image-stop-signal-test.sh plays the k8s stop (image's declared signal, a session open). Red on master image 8181aebc: StopSignal empty -> SIGTERM -> 'received smart shutdown request', still running after 30 s (statbus_a tmp/test-1qdkwf-red2.log). Green on 8f820948 (STOPSIGNAL SIGINT): 'received fast shutdown request', stopped in 1 s, next start 'database system was shut down at' (tmp/test-1qdkwf-green2.log). Landed 91ed1a4f1.
landed 91ed1a4f1 on master 2026-12-17 (cc7df7287 test, 8f820948b STOPSIGNAL SIGINT, 91ed1a4f1 test fix). Check 1 is the k8s rollback on a real box: rerun snail's walk on argo or flux with images at 91ed1a4f1 or later; 'switch db off' should take seconds and the next db start log no 'not properly shut down'.
master CI on 91ed1a4f1: Fast Tests, Go Test, Images, Harness Selftest, app build & lint success. (The 'CI Verdicts: Upgrade Arc Harness failure' listed under this commit is the verdict recorder, which runs on master's head: it recorded the intended RED run 50051179567 of fix/2rex64, not a run at 91ed1a4f1.) Open: check 1 on a k8s box.
landed cc7df72 on master 2026-12-17: test: the db image stops with a fast shutdown on its own stop signal, as…
landed 8f82094 on master 2026-12-17: db image: STOPSIGNAL SIGINT, so Kubernetes stops PostgreSQL with a fast shutdown…
snail 16:23: owner's go for boxes. Branch feat/k8s-prototype merged master at 4d6cad0bf (has 91ed1a4f1); walking check 1 on flux: site from nothing at 24f5e1d66, failed-migration to a fixture on it; evidence the rollback's 'switch db off' duration and db-0's next start log.
check 1: snail, flux k8s box 2026-12-17, branch feat/k8s-prototype 24f5e1d6 (merged master 4d6cad0bf, has 91ed1a4f1 STOPSIGNAL SIGINT): failed-migration 24f5e1d6 -> fc9c7a05. The rollback's 'switch app worker rest db off' ran 16:38:09 -> 'Applied' 16:38:12 (3 s; before the fix 2 min then SIGKILL); the forward stop 'switch db off' 16:37:06 -> 16:37:09. The restored db's next start 16:38:34: 'database system was shut down at 2026-12-17 16:37:07 GMT', no 'not properly shut down', db-0 0 restarts. Logs: statbus_c tmp/k8s-gate/walk-1qdkwf-flux.pod.log, walk-1qdkwf-flux.db-0.log. (The rollback itself then stopped at ROLLBACK_SCHEMA_FLOOR_FAILED for an unrelated cause: the fixture's old-versioned migration fell below the new daemon floor; harness fixed in the next commit, reported to hibiscus.)
## History
- 2026-12-17T07:19 todo -> doing/active (take with ck1crs)
- 2026-12-17T11:50 doing/active -> done (done); was doing_since: 2026-12-17T07:19; doing_with: ck1crs
