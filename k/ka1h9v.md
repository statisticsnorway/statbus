---
id: ka1h9v
title: "k8s: pods run under RuntimeDefault AppArmor once the containerd signal fix is in"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzyj"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["bat","hibiscus"]
done_at: "2026-12-22T15:18"
---

## Goal
StatBus pods run under RuntimeDefault AppArmor on current k3s, with no Unconfined override, so they pass Pod Security baseline.

## Purpose
Unconfined fails Pod Security baseline; clusters that enforce it refuse StatBus. The override was a workaround for a containerd defect, not a need of StatBus.

## Principle
Decide on evidence from a real node: show the denial on the old pin (red) and its absence on the fixed one (green) before changing any default; the owner decides.

## Details
- Defect: containerd issue 14485 (RuntimeDefault labels containers cri-containerd.apparmor.d//&unconfined; kernel denies signals between a container's processes). Fix: containerd PR 14487.
- Seen: Ubuntu 26.04.1, kernel 7.0.0-44, k3s v1.37.2+k3s1 (containerd 2.3.7-k3s1).
- 2026-12-20 manual box: kernel 7.0.0-48, k3s v1.37.4+k3s1: cluster-setup's signal probe saw no denial and the journal had none (ydsefs).
- Change if proven: drop appArmorProfiles Unconfined from ops/k8s/site-up.sh, the values.yaml comment and the doc/kubernetes-install.md note; the chart default is already RuntimeDefault.

## Depends on

## Acceptance
- [x] On the old k3s pin the node journal shows apparmor DENIED operation=signal and cluster-setup --check names it
- [x] On current k3s, a site without Unconfined installs, upgrades and rolls back with no apparmor DENIED in the node journal; containerd version recorded
- [x] The owner's decision is recorded, and defaults change only after it

## Notes

Evidence 2026-12-20 (manual box, private clone, flux stack, kernel 7.0.0-48): RED k3s v1.37.2+k3s1 / containerd v2.3.7-k3s1: journal apparmor DENIED operation=signal peer=cri-containerd.apparmor.d//&unconfined (coredns, source-controller, metrics-server); sb k8s cluster-setup --check: 'AppArmor signal denials | yes' and fault named (tmp/ka1h9v-red-check.log). GREEN k3s v1.37.4+k3s1 / containerd v2.3.8-k3s1, site without appArmorProfiles (all six pods RuntimeDefault): site-up 41be4050 and 4c11ba3a PASS; run.sh failed-migration 4c11ba3a->f3dc69bc PASS (rolled back, data kept); happy-upgrade 4c11ba3a->30d63ece PASS; 0 signal denials in the node journal (tmp/ka1h9v-green-*.log). Defaults unchanged: owner decides (snail).

check 1: tmp/ka1h9v-red-check.log + journal on v1.37.2/containerd 2.3.7-k3s1

check 2: v1.37.4/containerd 2.3.8-k3s1: install, failed-migration rollback, happy-upgrade PASS, 0 signal denials

check 1: k3s v1.37.2+k3s1/containerd v2.3.7-k3s1: journal signal DENIED; cluster-setup --check 'AppArmor signal denials | yes' + fault (tmp/ka1h9v-red-check.log)

check 2: k3s v1.37.4+k3s1/containerd v2.3.8-k3s1, no appArmorProfiles: install, failed-migration rollback, happy-upgrade PASS, 0 signal denials (tmp/ka1h9v-green-gates.log)


check 1: k3s v1.37.2+k3s1/containerd v2.3.7-k3s1: journal signal DENIED; cluster-setup --check 'AppArmor signal denials | yes' + fault (tmp/ka1h9v-red-check.log)
check 2: k3s v1.37.4+k3s1/containerd v2.3.8-k3s1, no appArmorProfiles: install, failed-migration rollback, happy-upgrade PASS, 0 signal denials (tmp/ka1h9v-green-gates.log)
check 3: Owner 2026-12-22 in chat: yes, if an official release fixes it; k3s v1.37.4+k3s1 (stable channel) and containerd 2.3.8/2.4.3 do. Recorded in doc/design/kubernetes-helm-argo.md N1; defaults changed after it in 792b3844a
## History
- 2026-12-20T15:03 todo -> doing/active (take)
- 2026-12-20T15:04 doing/active -> doing/review (review: bat ticked the last own check)
- 2026-12-20T15:04 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-21T11:10 handed to hibiscus: bat's session ended (closed 2026-12-20 20:25)
- 2026-12-22T15:18 doing/review -> done (done); was doing_since: 2026-12-20T15:03; review_by: hibiscus; review_since: 2026-12-20T15:04
