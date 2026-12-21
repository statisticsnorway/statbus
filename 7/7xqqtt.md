---
id: 7xqqtt
title: "k8s: pg_dump backups get their own volume, db-backups, apart from snapshots"
state: "done"
type: feature
priority: ""
assignee: ["herb"]
labels: []
rank: "zzzzzzzzzzy3"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
model: "claude-opus-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","herb"]
done_at: "2026-12-20T18:03"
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
- [x] On argo and flux boxes happy-upgrade finds a dump younger than 24 h on db-backups and none on db-snapshots; full k8s gate set passes on both
- [x] Smoke green with -f from=v2026.12.2-rc.05 at the tip
- [x] volumes.yaml, doc/kubernetes-install.md, doc/kubernetes-cluster-admin.md and design row L5 describe the volumes as built

## Notes


check 1: 0cd5e64c: TestBackupsHaveTheirOwnVolumeAtTheServersPath red tmp/7xqqtt-unit-red.log (DumpsDir at snapshot volume) green tmp/7xqqtt-unit-green.log; first start clones beside the db-backups mount: TestFirstStartInstallsOnce red tmp/7xqqtt-firststart-red.log (clone into non-empty ~/statbus) green tmp/7xqqtt-firststart-green.log
snail 2026-12-20: fresh install at 0cd5e64c0 on the manual box (argo stack) fails: statbus-upgrader first start 'rename /home/statbus/.statbus-clone/.git /home/statbus/statbus/.git: permission denied', CrashLoop (tmp/try-site-up-7xqqtt-firststart.log). Likely: the db-backups mount at <checkout>/dbdumps makes the runtime create the checkout dir as root before first start. Sent to herb to fix red then green with a fresh install in the box proof.
check 2: happy-upgrade red at c1f2a260 (tmp/7xqqtt-gate-argo-red-summary.txt: no dump on the backups volume). Green at 7996f129, all 12 gates PASS on flux (tmp/7xqqtt-gate-flux-green-summary.txt) and argo (missing-images, unsigned-target tmp/7xqqtt-gate-argo-green-part1-summary.txt; rest tmp/7xqqtt-gate-argo-green-part2-summary.txt after an argo site-up stopped in cluster-setup 'make the StatBus administrator's token' at 20:50, tmp/7xqqtt-argo-siteup-token.log, not bat's 21:52 kill). happy-upgrade: dump <24h on db-backups, none on db-snapshots. Fresh installs each gate. Found and fixed on the way: c3854317 (init container makes ~/statbus), 4c11ba3a (default-container), afd47f3a (selftest fake).
check 3: Smoke run 50685291526 success, -f from=v2026.12.2-rc.05 at 7996f129 (ref test/7xqqtt-smoke, since deleted; the moving tip had no images yet)
check 4: volumes.yaml (db-snapshots/db-backups comments), values snapshotsStorage/backupsStorage, doc/kubernetes-install.md volumes+sizes, cluster-admin storage covered by cluster-setup's storage check (ydsefs rewrite; link 0b500565), design L5 row with owner note (aa9ec484)
Reflection (open, 2026-12-20, herb): nothing misled me; gap: the shared checkout's working tree (gate-site.sh, ./sb) changed under running gates, and 'run committed copies' covers only gates.sh/run.sh
## History
- 2026-12-20T11:56 todo -> doing/active (take)
- 2026-12-20T18:01 doing/active -> doing/review (review: herb ticked the last own check)
- 2026-12-20T18:01 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T18:02 answered review, by snail, for herb (doing/review -> doing/active):
  > review by snail
  looks right: reviewed 0cd5e64c, c3854317, 4c11ba3a, afd47f3a; DumpsDir is the server's, the clone-beside handles the pre-made mount point and a crash before rename (RemoveAll), init container makes ~/statbus as statbus, evidence red/green per check. The 20:50 argo token stop is being diagnosed separately by herb.
- 2026-12-20T18:02 answer 1 not delivered to herb: no jcode session named herb works in /Users/jhf/ssb/statbus_c; herb's session session_herb_1797785753842_c22254ec98614603 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T18:02 answer 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T18:03 doing/active -> done (done); was doing_since: 2026-12-20T11:56
- 2026-12-20T18:03 herb read the answer: hug task done 7xqqtt
