---
id: 5amxt1
title: "k8s: Caddy reads the maintenance folder from its own volume, as on a server"
state: "doing"
type: feature
priority: ""
assignee: ["chicken"]
labels: []
rank: "zzzzzzzzzzzv"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
doing_since: "2026-12-20T17:58"
stage: "active"
model: "claude-opus-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","chicken"]
---

## Goal
On Kubernetes Caddy serves the maintenance page, live upgrade log, logs and health reading from a maintenance volume the upgrader writes.

## Purpose
Owner 2026-12-20 (L12/L13): Kubernetes mirrors the server's one maintenance folder (404pxw); today Kubernetes has a ConfigMap marker but no live log and no health reading.

## Principle
Mirror the server: the folder ~/statbus/maintenance/ is its own volume (separation and containment), written by the upgrader, mounted read-only by Caddy; Caddy runs on the db's node. Remove the ConfigMap statbus-maintenance and cli/internal/k8s/maintenance.go, no compatibility path.

## Details
Waits for 404pxw on master (hibiscus's worker evergreen, branch feat/404pxw-maintenance-folder); rebase onto it first. Chart: PVC maintenance, upgrader mounts it at the checkout's maintenance/, proxy mounts it read-only with affinity to the db node. The upgrade that adds it must handle a live site: the folder starts empty.

## Depends on

- 404pxw
## Acceptance
- [x] Unit test, red before: the chart renders a maintenance PVC mounted read-write by the upgrader and read-only by the proxy, and no ConfigMap statbus-maintenance
- [ ] On argo and flux boxes, during happy-upgrade the site's maintenance page shows the live upgrade log and /monitor returns the health reading; full gate set passes

## Notes

check 1: 2b6da8e10 (local in tmp/5amxt1-tree, on master+branch merge, awaiting cherry-pick after snail's rebase): TestChartMountsTheMaintenanceFolderAsItsOwnVolume red before (tmp/test-5amxt1-red.log: ConfigMap statbus-maintenance rendered, no claim maintenance), green after; k8s/upgrade/cmd packages pass; selftest: maintenance scenarios ok, happy-upgrade fails on 7xqqtt's dump check (fake kubectl lacks mountpoint arm, reported to herb)

Manual box (argo stack, fsn1), interactive install at afd47f3a, upgrade to 86f7e0fc scheduled through the UI's RPC (test/k8s/ui-schedule.sh) completed in ~70s. Watch every ~5s (tmp/5amxt1-watch/index.txt): during it / served 503 '<title>StatBus — Upgrading' page referencing upgrade-progress.log; /upgrade-progress.log 200 growing 926->1589->2210->2638->4076->4872 bytes ending 'Upgrade to 86f7e0fc complete.'; /monitor 200 status 'upgrading' throughout. After: / 307 again. Argo+flux gate runs still owed for check 2.


taking over from bird
## History
- 2026-12-20T17:58 todo -> doing/active (take)
