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
Every cluster-setup failure is diagnosed to its cause, so a site's first install never stops on an unexplained error

## Principle
Reproduce first with kubectl's stderr shown (36dbe1337); fix the cause, not a blind retry; minimal change

## Details
Seen once: argo gate site-up at 7996f129, 20:50 2026-12-20, cluster-setup stopped after the checks with 'make the StatBus administrator's token: exit status 1' (tmp/7xqqtt-argo-siteup-token.log); earlier site-ups in the run passed. The call: kubectl -n NS create token statbus-site-admin --duration=720h (cli/cmd/k8s_cluster_setup.go writeSiteKubeconfig); 36dbe1337 shows kubectl's stderr. Hypotheses: check pods' timing, namespace just recreated (old one Terminating), ServiceAccount not yet readable, tunnel. Repro: loop cluster-setup's sequence on the manual box (stack argo), then delete it.

## Depends on

- j2bceg
## Acceptance
- [ ] The failure is reproduced with kubectl's stderr and its cause recorded
- [ ] A test fails before the fix and passes after (tmp/<id>-*-{red,green}.log)
- [ ] A loop of fresh re-sites on a box passes with no token failure

## Notes


Not reproduced: 30/30 fresh re-sites pass on the manual box (stack argo) at 2ac7ee65 with kubectl stderr shown: 20 plain (tmp/h1dzn7-loop1.log, tries tmp/h1dzn7-try-*.log), 10 forcing Argo CD's controller restart (tmp/h1dzn7-loop2.log). argo box k3s journal at the failure (tmp/h1dzn7-argo-k3s-journal.log): old namespace gone 20:50:40, check pods 20:51:21-35, token call ~20:51:35, no API-side error logged. Unique trait of the failing run: it alone found argocd-cmd-params-cm without the sync timeout and restarted the controller, so something changed the argo box between 20:49 and 20:50Z (asked bat whether a concurrent run touched it). Hypotheses refuted: namespace Terminating (log says created; journal shows deletion done 51 s earlier), check-pod timing and controller restart (30 tries).
Possible cause (snail): nothing stops two agents running site-up/gates/stack/rebuild on one box at once, and k8s-box stack/rebuild reset argocd-cmd-params-cm, matching the missing sync timeout at 20:50. Exclusive box claim filed as its own task.
Exclusive box claim landed (j2bceg, eae1076b): a concurrent box-changing job is now refused naming its holder. Whether cp-repro (bat, 20:44-20:47Z) hit the argo box is being checked by snail/bat.
## History
- 2026-12-20T18:03 todo -> doing/active (take)
- 2026-12-20T18:55 doing/depends -> doing/active (dependency j2bceg)
