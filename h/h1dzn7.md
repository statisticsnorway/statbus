---
id: h1dzn7
title: "k8s cluster-setup: diagnose 'make the administrator's token: exit status 1'"
state: "doing"
type: feature
priority: ""
assignee: ["herb"]
labels: []
rank: "zzzzzzzzzzzx"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
doing_since: "2026-12-20T18:03"
stage: "active"
model: "claude-opus-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["herb"]
---

## Goal
sb k8s cluster-setup makes the StatBus administrator's token every time on a freshly re-sited namespace, or fails naming why

## Purpose
Argo gate site-up at 7996f129 stopped once at 20:50 2026-12-20 in cluster-setup with 'make the StatBus administrator's token: exit status 1' (tmp/7xqqtt-argo-siteup-token.log); we diagnose every failure

## Principle
Reproduce first with kubectl's stderr shown (36dbe1337); fix the cause, not a blind retry; minimal change

## Details
kubectl -n NS create token statbus-site-admin --duration=720h at cli/cmd/k8s_cluster_setup.go after the checks. Hypotheses: check pods' timing, namespace just recreated (old one Terminating), ServiceAccount not yet readable. Repro: loop cluster-setup's sequence on one fresh box, then delete it.

## Depends on

## Acceptance
- [ ] The failure is reproduced with kubectl's stderr and its cause recorded
- [ ] A test fails before the fix and passes after (tmp/<id>-*-{red,green}.log)
- [ ] A loop of fresh re-sites on a box passes with no token failure

## Notes


## History
- 2026-12-20T18:03 todo -> doing/active (take)
