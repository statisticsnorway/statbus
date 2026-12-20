---
id: 7xqqtt
title: "k8s: pg_dump backups get their own volume, db-backups, apart from snapshots"
state: "doing"
type: feature
priority: ""
assignee: ["herb"]
labels: []
rank: "zzzzzzzzzzzs"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
doing_since: "2026-12-20T11:56"
stage: "active"
model: "claude-opus-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","herb"]
---

## Goal
On Kubernetes the scheduled pg_dump backups live on their own volume, db-backups, at the server's path, apart from upgrade snapshots.

## Purpose
Owner 2026-12-20: snapshots must keep working for upgrades even when backups fill their disk; separate volumes contain a disk-full to what caused it. Today dbdumps/ shares db-snapshots.

## Principle
Mirror the server: backups at <checkout>/dbdumps as dbdump.DumpsDir says, so the k8s runtime needs no path of its own. Clean ship: no k8s site is released, so no move of old dumps. Minimal change.

## Details
Today: helm/statbus/templates/volumes.yaml has db-data, db-snapshots (its comment wrongly says only snapshots), upgrader-home; proxy.yaml has proxy-data. cli/internal/k8s/runtime.go DumpsDir puts dumps at <snapshot volume>/dbdumps; the server's dockerRuntime.DumpsDir is dbdump.DumpsDir(projDir) = <checkout>/dbdumps. Change: new PVC db-backups (values db.backupsStorage, sized for the retained dumps, storageClass as the others), mounted in the upgrader pod at /home/statbus/statbus/dbdumps; GitRuntime.DumpsDir becomes dbdump.DumpsDir(ProjDir) or the shared runtime path; db-snapshots comment says snapshots only. Retention (PurgeDumpsIn, backupRetention) applies as on a server. test/k8s/run.sh happy-upgrade looks for the fresh dump at the new path and says 'on the backups volume'. Docs: doc/kubernetes-install.md volumes and sizes, doc/kubernetes-cluster-admin.md (separate volumes contain a full disk only with storage that enforces sizes; k3s local-path does not), design row L5.

## Depends on

## Acceptance
- [x] Unit test, red before: the k8s runtime's dumps directory is the server's <checkout>/dbdumps, and the chart mounts PVC db-backups there in the upgrader pod
- [ ] On argo and flux boxes happy-upgrade finds a dump younger than 24 h on db-backups and none on db-snapshots; full k8s gate set passes on both
- [ ] Smoke green with -f from=v2026.12.2-rc.05 at the tip
- [ ] volumes.yaml, doc/kubernetes-install.md, doc/kubernetes-cluster-admin.md and design row L5 describe the volumes as built

## Notes


check 1: 0cd5e64c: TestBackupsHaveTheirOwnVolumeAtTheServersPath red tmp/7xqqtt-unit-red.log (DumpsDir at snapshot volume) green tmp/7xqqtt-unit-green.log; first start clones beside the db-backups mount: TestFirstStartInstallsOnce red tmp/7xqqtt-firststart-red.log (clone into non-empty ~/statbus) green tmp/7xqqtt-firststart-green.log
snail 2026-12-20: fresh install at 0cd5e64c0 on the manual box (argo stack) fails: statbus-upgrader first start 'rename /home/statbus/.statbus-clone/.git /home/statbus/statbus/.git: permission denied', CrashLoop (tmp/try-site-up-7xqqtt-firststart.log). Likely: the db-backups mount at <checkout>/dbdumps makes the runtime create the checkout dir as root before first start. Sent to herb to fix red then green with a fresh install in the box proof.
## History
- 2026-12-20T11:56 todo -> doing/active (take)
