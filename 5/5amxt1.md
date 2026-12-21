---
id: 5amxt1
title: "k8s: Caddy reads the maintenance folder from its own volume, as on a server"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzo"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","chicken","snail"]
done_at: "2026-12-21T00:09"
---

## Goal
On Kubernetes Caddy serves the maintenance page, live upgrade log, logs and health reading from a maintenance volume the upgrader writes.

## Purpose
Owner 2026-12-20 (L12/L13): Kubernetes mirrors the server's one maintenance folder (404pxw); today Kubernetes has a ConfigMap marker but no live log and no health reading.

## Principle
Mirror the server: the folder ~/statbus/maintenance/ is its own volume (separation and containment), written by the upgrader, mounted read-only by Caddy; Caddy runs on the db's node.

## Details
Rebased onto 404pxw (done). Remove the ConfigMap statbus-maintenance and cli/internal/k8s/maintenance.go, no compatibility path. Chart: PVC maintenance, upgrader mounts it at the checkout's maintenance/, proxy mounts it read-only with affinity to the db node. The upgrade that adds it must handle a live site: the folder starts empty.

## Depends on

- 404pxw
## Acceptance
- [x] Unit test, red before: the chart renders a maintenance PVC mounted read-write by the upgrader and read-only by the proxy, and no ConfigMap statbus-maintenance
- [x] On argo and flux boxes, during happy-upgrade the site's maintenance page shows the live upgrade log and /monitor returns the health reading; full gate set passes

## Notes

check 1: 2b6da8e10 (local in tmp/5amxt1-tree, on master+branch merge, awaiting cherry-pick after snail's rebase): TestChartMountsTheMaintenanceFolderAsItsOwnVolume red before (tmp/test-5amxt1-red.log: ConfigMap statbus-maintenance rendered, no claim maintenance), green after; k8s/upgrade/cmd packages pass; selftest: maintenance scenarios ok, happy-upgrade fails on 7xqqtt's dump check (fake kubectl lacks mountpoint arm, reported to herb)

Manual box (argo stack, fsn1), interactive install at afd47f3a, upgrade to 86f7e0fc scheduled through the UI's RPC (test/k8s/ui-schedule.sh) completed in ~70s. Watch every ~5s (tmp/5amxt1-watch/index.txt): during it / served 503 '<title>StatBus — Upgrading' page referencing upgrade-progress.log; /upgrade-progress.log 200 growing 926->1589->2210->2638->4076->4872 bytes ending 'Upgrade to 86f7e0fc complete.'; /monitor 200 status 'upgrading' throughout. After: / 307 again. Argo+flux gate runs still owed for check 2.


taking over from bird
check 2: FROM=RUNSHA c6bd3e2e, air-gap level 1, argo and flux: full gate set PASS (tmp/k8s-gate/summary-{argo,flux}.txt, tmp/chicken/final-gates-*.out); during each happy-upgrade the site served 503 'StatBus — Upgrading' referencing upgrade-progress.log, /upgrade-progress.log 200 with lines advancing live, /monitor 'upgrading' (tmp/chicken/final-watch-{argo,flux}.txt, watcher tmp/chicken/maint-watch.sh)
handed over from chicken (claude-opus-5) to snail (claude-opus-5-5): worker session ended; reviewed by snail
## History
- 2026-12-20T17:58 todo -> doing/active (take)
- 2026-12-20T22:31 doing/active -> doing/review (review: chicken ticked the last own check)
- 2026-12-20T22:31 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-21T00:09 answered review, by snail, for chicken (doing/review -> doing/active):
  > review by hibiscus
  looks right (snail, reviewing in place of hibiscus per the owner's team split): PVC maintenance rw in the upgrader at the checkout's maintenance/, ro in the proxy with affinity to the upgrader's node; ConfigMap and maintenance.go gone, no compatibility path; the ro-beside-rw mount is the same storage need cluster-setup checks (ydsefs). Box proof on argo+flux: 503 upgrading page, live progress log, /monitor upgrading.
- 2026-12-21T00:09 answer 1 not delivered to chicken: no jcode session named chicken works in /Users/jhf/ssb/statbus_c
- 2026-12-21T00:09 answer 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-21T00:09 doing/active -> done (done); was doing_since: 2026-12-20T17:58
