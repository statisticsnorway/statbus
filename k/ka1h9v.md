---
id: ka1h9v
title: "k8s: pods run under RuntimeDefault AppArmor once the containerd signal fix is in"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzy"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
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
- [ ] On the old k3s pin the node journal shows apparmor DENIED operation=signal and cluster-setup --check names it
- [ ] On current k3s, a site without Unconfined installs, upgrades and rolls back with no apparmor DENIED in the node journal; containerd version recorded
- [ ] The owner's decision is recorded, and defaults change only after it

## Notes
