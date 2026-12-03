---
id: ayq66p
title: "Database first start proves completion with a marker"
state: "done"
type: feature
priority: "high"
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzh"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-03T05:32"
---

## Goal
A database whose first initialization never finished can never start as healthy.

## Purpose
A kill during initdb, before init-db.sh writes its sentinel, leaves a cluster that boots healthy with no roles (seen on Kubernetes, N2 on 3rpv14); the same can happen on a server.

## Principle
Positive proof of completion, not evidence of failure. One release: a site upgrading directly from any older version must boot. Never delete data automatically except the existing unfinished-hook wipe.

## Details
init-db.sh writes PGDATA/.statbus-init-complete as its last act. start-postgres.sh: PG_VERSION present and no marker -> start postgres socket-only, check the StatBus roles exist; yes -> write the marker and boot (pre-marker cluster); no -> refuse with an error naming ./sb install. ./sb install detects the refused state, wipes and re-initializes. Keep .statbus-init-incomplete handling. Works for servers (master) first; feat/k8s-prototype rebases on it.

## Depends on

## Acceptance
- [x] A cluster killed during initdb refuses to start with an error naming ./sb install, and ./sb install brings it to a working database
- [x] An existing database without the marker boots after upgrade and gains the marker
- [x] A fresh install has the marker
- [x] A new install killed after its roles exist but before the marker is not accepted as complete (the .statbus-init-incomplete handling catches it)

## Notes

For hibiscus (owner 2026-12-02 19:58): build on master; feat/k8s-prototype (3rpv14) rebases on it. Also FYI: e4wpqz harness fix landed on master as bb6eae09d.

Delegated 2026-12-02 21:16 to dromedary in statbus_a.

dromedary c8c95994: init-db.sh writes .statbus-init-complete last; start-postgres.sh probes markerless clusters socket-only (roles+app db) -> marker+boot, else refuse naming ./sb install + .statbus-init-refused; install step 8 plants .statbus-init-incomplete in a refused volume (existing wipe re-inits). Red (old scripts, tmp/ayq66p/red.log): initdb-only cluster boots healthy with 0 roles. Green (tmp/ayq66p/green.log, scratch containers via tmp/ayq66p/harness.sh): initdb-only and partial-initdb refused exit 1; refused + planted sentinel -> healthy, 6 roles, marker; kill-after-roles (sentinel present) wiped and re-inited; premarker gains marker; fresh has marker. Slot a real db (pre-marker) restarted: 'predates the completion marker. Writing it', healthy, data intact. Go test TestRunStartServicesReinitializesRefusedDatabase green. Pending: CI + per-commit image in a real guest.

hibiscus review of c8c95994: accepted. Kill after roles exist leaves init-db.sh's sentinel, so the wipe re-initializes; markerless cluster without sentinel is admitted only when all 6 roles and app db exist; marker written before sentinel removal. Real-guest evidence comes from the rc.02 ladder (0-happy-upgrade, smoke).

hibiscus accepted c8c95994. The real-guest check for checks 1-3 comes from tonight's rc.02 ladder (0-happy-upgrade + smoke run); hibiscus ticks them from it. No token copied.

check 4: dromedary's harness tmp/ayq66p/harness.sh on slot a's image, commit c8c95994: init-db killed after roles exist leaves .statbus-init-incomplete; next start wipes and re-initializes (6 roles, marker). Container-level is the level this behaviour lives at; reviewed by hibiscus.

Real-guest regression: LXD fleet 46986349130, 0-install-over-v2026-09-0-schema on a1876753. v2026.09 pre-marker volume: start-postgres.sh socket-only probe fails 'pg_ctl: could not open PID file postmaster.pid: Permission denied' and the db restart-loops (refused). The probe probably runs before docker-entrypoint's chown of PGDATA. Log: statbus_test tmp/5y6670-fleet/lxd-fleet-comparison/*0-install-over-v2026-09*failure*.log (reported by 5y6670)

dromedary 0dc7c960: fleet 46986349130 (0-install-over-v2026-09-0-schema) refused every pre-marker db: v2026.09 image postgres uid 101 vs 999 now; probe ran pg_ctl before the entrypoint chown -> Permission denied on postmaster.pid. Fix: probe prepares PGDATA like docker_create_db_directories first; an unstartable cluster exits 'data left untouched' without .statbus-init-refused (install never wipes it). Red tmp/ayq66p/olduid-red.log (chown 101:102 pre-marker -> refused, exact fleet error); green tmp/ayq66p/olduid-green.log (healthy, marker; all earlier cases unchanged; partial-initdb no longer marked for wipe). Real-guest confirmation pending.

Blocker from fleet 46986349130 fixed by dromedary in 0dc7c9607: v2026.09 images ran postgres as uid 101 (now 999); the probe now hands PGDATA to postgres as docker_create_db_directories does before pg_ctl; an unstartable cluster exits with data untouched and no refused file. Red/green tmp/ayq66p/olduid-{red,green}.log. hibiscus review: also a psql failure must not mark refused (follow-up). Real-guest gate: 0-install-over-v2026-09-0-schema on the follow-up SHA (humpback).

dromedary follow-up: only an 'f' answer from the roles query marks .statbus-init-refused; psql failure exits 'data left untouched'. Red on 0dc7c960 (tmp/ayq66p/psqlfail-red.log: fake psql exit 2 -> .statbus-init-refused written); green (tmp/ayq66p/psqlfail.log: untouched, no statbus files; olduid, hookless, partial-initdb, refused-then-repair, fresh unchanged).

Follow-up b6db22bc8 (dromedary): only a roles query answering 'f' marks .statbus-init-refused; psql failure or any other answer exits with data untouched. Red on 0dc7c9607 (fake psql exit 2 wrote refused), green tmp/ayq66p/psqlfail.log; other harness cases unchanged. Reviewed by hibiscus.

Scope clarified (hibiscus): the upgrade guarantee in check 2 covers databases whose first initialization finished (they gain the marker); an unfinished cluster refuses. Check 1's 'working database' means all six StatBus roles and the app database.

Real-guest gate PASS (humpback): 0-install-over-v2026-09-0-schema with --from cd47eedcc and TO b6db22bc8 passed on the LXD box in 351s. A v2026.09.0 box was installed to b6db22bc: row completed, health 200. Log: statbus_test tmp/5y6670-scratch/lxd-s2-pinned-b6db22bc/tmp/lxd-stage2-b6db22bc-20261202T233601/0-install-over-v2026-09-0-schema.log

Real-guest gate PASS (humpback 23:46): 0-install-over-v2026-09-0-schema on b6db22bc8 (--from cd47eedcc, no tag) on the LXD fleet box, 351 s: a v2026.09.0 box installed to b6db22bc, upgrade row completed, schema 20261202220054, health 200, CA-verified HTTPS. Log: statbus_test tmp/5y6670-scratch/lxd-s2-pinned-b6db22bc/tmp/lxd-stage2-b6db22bc-20261202T233601/0-install-over-v2026-09-0-schema.log.

check 2: dev.statbus.org (statbus_dev@niue), now v2026.12.2-rc.04: cluster created 2026-11-08 (PG_VERSION mtime) without the marker; the dev canary upgrades (rc.02 onwards) booted it and wrote $PGDATA/.statbus-init-complete at 2026-12-03 01:05 UTC; db healthy on rc.04. Read 04:34 UTC with docker exec statbus-dev-db ls. Also: rc.04 fleet 0-install-over-v2026-09-0-schema PASS (pre-marker v2026.09.0 database upgraded to rc.04).

check 3: Fresh install of v2026.12.2-rc.04 on the LXD fleet host (base s2-base-v2026-12-2-rc-04-installed-v2026-12-2-rc-04-standalone, built by fleet 47029526158): lxc file pull of /var/lib/docker/volumes/statbus-test-db-data/_data/.statbus-init-complete succeeds; .statbus-init-incomplete and .statbus-init-refused absent. Read 04:34 UTC.

Check 1 on a real rc.04 guest (LXD ayq66p-initdb-0451, copied from the hardened base): NOT met for a kill inside initdb's bootstrap.
(a) Kill inside init-db.sh at step 4/8 (tmp/ayq66p-initdb-1-kill.log, -2-refusal.log, -2-dblog-full.log): the next start finds the old .statbus-init-incomplete sentinel, prints FATAL-RECOVERY, wipes, re-inits by itself, healthy with .statbus-init-complete. No refusal, so ./sb install isn't needed.
(b) Fresh volume, kill at initdb 'running bootstrap script' (tmp/ayq66p-initdb-3-kill-initdb.log, -4, -5): the cluster has PG_VERSION but no marker. On each start the socket-only probe gets 'the database system is in recovery mode', pg_ctl stop times out after 60s, it prints 'could not check ... (psql answered: error). The data is left untouched', and docker restarts it in a loop. It never names ./sb install and leaves no .statbus-init-refused.
(c) ./sb install on (b) exits 0 at once saying 'the install state could not be determined safely; nothing was changed' (tmp/ayq66p-initdb-6-sb-install.log). So it cannot bring the cluster back.
Gap: b6db22bc's 'only f is refused' treats a bootstrap-killed cluster as possibly holding data. That cluster never got past initdb, so it holds none.

Fix 060b6ae2e (master, images built): start-postgres.sh decides from disk. If a markerless cluster has no base/<oid> >= 16384 and an empty pg_tblspc, it plants .statbus-init-incomplete and the wipe re-initializes it. Clusters it still cannot judge exit naming ./sb install or the sentinel. ./sb install's detection refusal points at docker compose logs db. Test test/postgres/start-postgres-first-start.sh: red on rc.04 (tmp/ayq66p/first-start-red.log: bootstrap-killed, initdb-only and the ./sb install hint fail), green on 060b6ae2 (first-start-green.log: all 8 PASS). go test ./cmd and ./internal/install pass. Pending: guest green on 060b6ae2 and the v2026.09 pre-marker install. The guest is stopped at hibiscus's request (running guests block fleet-busy.sh).

hibiscus review of 060b6ae2e: accepted. The rule decides from files: no base/<oid> >= 16384 (FirstNormalObjectId) and empty pg_tblspc means only initdb's template1/template0/postgres exist, so no StatBus data can exist and planting the sentinel for the existing wipe is safe. A pre-marker cluster always has its app database (oid >= 16384), so it still goes through the probe and never gets wiped. The undeterminable paths now name ./sb install and the sentinel, and install's detection refusal points at the db log. CI on 060b6ae2e: Go Test, Images green. Remaining for check 1: guest green run (dromedary, bootstrap kill on 060b6ae2), and the commit-pair fleet 15068b7f9 -> 060b6ae2 for 0-install-over-v2026-09-0-schema.

check 1: rc.04 guest red: a kill during initdb bootstrap left base/1 only. The container restart-looped with 'psql answered: error ... data left untouched', and ./sb install refused with 'could not be determined safely' (tmp/ayq66p-initdb-3..7). Green on 060b6ae2e, same guest: a kill during bootstrap leaves base/1 and no markers. The first install stops at Services. ./sb install restarts db, which logs 'no database beyond initdb's template0, template1 and postgres', then FATAL-RECOVERY, re-init, init-db [8/8] done. ./sb install rc=0. Six roles (anon,authenticated,authenticator,notify_reader,statbus_notify_test,statbus_test), app db statbus_test, .statbus-init-complete, auth_status HTTP 200 (tmp/ayq66p-initdb-8-green.log, -9-green-dblog.log). Local test test/postgres/start-postgres-first-start.sh: red rc.04, green 060b6ae2 (tmp/ayq66p/first-start-*.log).


Reflection (open, 2026-12-03, hibiscus): dromedary (did the work): 'Diagnose every failure' guided well. Gap: nothing said a running LXD guest blocks fleet-busy.sh, so the LXD host rules should say to stop your guests between steps. And check 1's 'killed during initdb' needed to say inside initdb's bootstrap, because a kill inside init-db.sh already recovered.
## History
- 2026-12-03T05:32 todo -> doing/active (take with ck1crs)
- 2026-12-03T05:32 doing/active -> done (done); was doing_since: 2026-12-03T05:32; doing_with: ck1crs
