---
id: p9j6fy
title: "k8s: the health reading measures each volume against its own size"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzi"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["bird","hibiscus","snail"]
done_at: "2026-12-20T23:59"
---

## Goal
On Kubernetes the disk check reports each StatBus volume's fill against its own size, warning before a full volume stops anything.

## Purpose
Found 2026-12-20: DiskProbe measures one filesystem against the server's 20/40 GB free policy; in the pod that is upgrader-home (5 GiB), critical forever on size-enforcing storage, and blind to db-data, db-snapshots, db-backups and maintenance.

## Principle
Same check name and reading as a server; the measurement follows the platform: one disk on a server, each mounted volume in the pod. Thresholds by fill fraction for volumes (warn 80%, critical 90%), the server's policy unchanged.

## Details
cli/internal/monitor/probes.go DiskProbe and monitor.go diskCheck; the upgrader pod mounts upgrader-home, db-data, db-snapshots, db-backups (7xqqtt) and later maintenance (404pxw). The reading names the full volume. On k3s local-path all volumes share the node disk; the measurement then shows the node disk for each, which is still true.

## Depends on

## Acceptance
- [x] Unit test, red before: in the k8s runtime the disk check reports each mounted volume and flags one above 80% as warning and above 90% as critical
- [x] On a box, filling db-backups past 90% turns the reading critical naming db-backups, and freeing it returns to ok

## Notes

snail 2026-12-20: dep on 7xqqtt dropped for the code; the box proof needs 7xqqtt's db-backups volume, so it runs after 7xqqtt is done. Assigned to bird.


check 1: 5120286f2: TestDiskCheckJudgesEachVolumeByItsOwnFill red without the volume branch (tmp/test-p9j6fy-red.log: ok "0 GB free" for 85%/95%), green after; GitRuntime.Volumes names upgrader-home, db-data, db-snapshots, db-backups (TestHealthReadingMeasuresEachMountedVolume); upgrader wiring TestMonitorProbesMeasureTheRuntimesVolumes
check 2: Manual box (fsn1, argo stack) at afd47f3a, installed interactively. local-path does not enforce sizes, so db-backups' PV dir was given its own 1G loop ext4 on the node and the upgrader restarted. dd 860M -> df 96%; /monitor at 20:18:42 disk critical 'db-backups 95% full (0 GB free)' (tmp/p9j6fy-monitor-full.json). rm -> /monitor at 20:20:42 disk ok '5 volumes, fullest upgrader-home 6% full' (tmp/p9j6fy-monitor-freed.json).
Follow-up filed: qm20wj (services/api/site probes are compose-only on k8s; /monitor reads api/site critical on a healthy site).
handed over from hibiscus (claude-opus-5) to snail (claude-opus-5-5): worker session ended; snail reviewed it (looks right) and closes it
## History
- 2026-12-20T13:26 todo -> doing/active (take with cdmzy6)
- 2026-12-20T15:21 doing/active -> doing/review (review: bird ticked the last own check)
- 2026-12-20T15:21 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T18:31 handed to hibiscus: bird's session ended (closed 2026-12-20 16:10)
- 2026-12-20T22:40 answered review, by snail, for hibiscus (doing/review -> doing/active):
  > review by snail
  looks right: volumesCheck judges each volume by its own fill, names every volume past 80% fullest first, critical past 90%; box proof named db-backups. (bat's try-it note 'names only the fullest' describes the ok case.)
- 2026-12-20T22:40 answer 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T23:59 doing/active -> done (done); was doing_since: 2026-12-20T13:26; doing_with: cdmzy6
