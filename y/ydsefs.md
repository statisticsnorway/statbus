---
id: ydsefs
title: "k8s: one command for the cluster team, sb k8s cluster-setup"
state: "done"
type: feature
priority: ""
assignee: ["bat"]
labels: []
rank: "zzzzzzzzzzy8"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["bat"]
done_at: "2026-12-20T18:06"
---

## Goal
The cluster team prepares a site with one command, sb k8s cluster-setup, that plans, applies on yes, checks, and writes the send-back file.

## Purpose
Owner 2026-12-20: easy onboarding for operations is a target; the server has setup-ubuntu-lts.sh, Kubernetes has a seven-section manual page. We help the cluster team plan and do it; we never take control of their cluster.

## Principle
Each party acts once: the cluster team runs it first with their own rights, then install.sh --k8s finds everything in place. Show the plan and ask before changing anything; ask for the team's decisions (storage class, 5432 entrypoint), never guess. Same tool in our boxes, so every gate run tests it. Clean ship: replaces the hand steps and namespace-admin-kubeconfig.sh, no parallel path.

## Details
Sections of doc/kubernetes-cluster-admin.md: 1 namespace + admin kubeconfig (today ops/k8s/namespace-admin-kubeconfig.sh); 2 Argo CD/Flux objects (today install.sh --k8s writes statbus-gitops.yaml for them), repository credentials (read-only deploy key) and on Argo CD the host key in argocd-ssh-known-hosts-cm, Argo CD sync timeout (show, ask, set, restart controller); 3 upgrader grant (today statbus-upgrader-grant.yaml) and optional Traefik postgres entrypoint; 4 Kube API addresses (read); 5 registry mirror stays by hand on nodes, the command tests that our images pull through it; 6 AppArmor: a test pod checks whether one process may signal another in a container (no node login); 7 storage: test pods show two pods on one node share a ReadWriteOnce volume and whether sizes are enforced, then clean up. Modes: default plan, confirm, apply, check, write the send-back file (filled checklist + kubeconfig); a write mode (e.g. --write DIR) gives the YAML only, for kubectl, a UI's Import YAML (Argo CD, Rancher, OpenShift) or the team's own GitOps repository and a Sync click; a check mode runs the checks alone. Inputs: site repository URL and its read-only deploy key, namespace, GitOps tool (detected). Order changes: install.sh --k8s stops writing statbus-gitops.yaml and the grant file and checks they are applied instead. ops/k8s-box.sh runs this command in place of its own cluster-team steps. Runs where sb runs (Linux, macOS; WSL on Windows).

## Depends on

## Acceptance
- [ ] ~~x~~ (not relevant: placeholder from a failed create, snail, 2026-12-20)
- [x] Unit tests, red before: the plan lists every object per GitOps tool; the YAML-only mode writes exactly what apply creates; each check names what is missing
- [x] On argo and flux boxes, ops/k8s-box.sh prepares the cluster only through sb k8s cluster-setup, then install.sh --k8s on a fresh site succeeds with no hand step; full k8s gate set passes on both
- [x] The check mode on a box with a fault (no sync timeout, storage that cannot share, AppArmor signal denial) names that fault and exits non-zero
- [x] doc/kubernetes-cluster-admin.md becomes: run this command, then send back its file; the registry mirror on nodes is the only manual section left
- [x] install.sh --k8s on a box whose storage class cannot share a volume between db and upgrader stops with a message naming the class and the storageClass setting

## Notes

Owner 2026-12-20 (storage class): the check mode verifies the default storage class gives ReadWriteOnce volumes pods on the same node can share and enforces each volume's size; the checklist gets that line; install.sh --k8s fails clearly when the upgrader cannot mount the db's volumes, naming the class and pointing to storageClass. Part of this task.


check 2: red: tmp/ydsefs-red.log (build fail, undefined ClusterPlan); green: tmp/ydsefs-green.log; clustersetup_test.go plan per tool, --write == apply manifests, MissingObjects names each; 7e87ee610
Code 7e87ee610, docs ba3cd5552 (bird's Git-mirror block kept intact). Check 6 code: waitPodInstalled + k8s.VolumeShareFault, unit-tested; needs box run. Waiting for snail's boxes for checks 3,4,6 and ops/k8s-box.sh switch.
check 5: ba3cd5552: doc/kubernetes-cluster-admin.md = run sb k8s cluster-setup, send back statbus-send-back/; registry mirror (+bird's Git mirror) only by hand
Manual box (fresh, from a private clone with tmp/ydsefs-box.patch), version 41be4050: argo stack site-up PASS (cluster-setup applied 10 objects, checks green, site answers, admin logs in; tmp/ydsefs-siteup-argo.log, send-back tmp/ydsefs-sendback-argo.md); flux stack rebuild + site-up PASS (tmp/ydsefs-siteup-flux.log). --check: healthy exit 0; with sync timeout 0, upgrader Role deleted, unprovisionable StorageClass it named all three and exit 1 (tmp/ydsefs-check-fault.log). AppArmor probe found no denial on kernel 7.0.0-48/k3s v1.37.4 (none in journal either), so the denial fault is unit-tested only. Check 6 Multi-Attach cannot occur on single-node local-path: unit-tested only. Fix from the run: 39f813974. Box deleted, clone removed. Patch waits for herb's gate set.
check 4: manual box argo 41be4050: --check healthy exit 0; sync timeout 0 + Role deleted + unprovisionable class -> all named, exit 1 (tmp/ydsefs-check-fault.log). AppArmor denial unit-tested only: box kernel 7.0.0-48/k3s v1.37.4 shows no denial
Box wiring 86f7e0fc0: site-up runs cluster-setup (site's ./sb, from the site folder); k8s-box no longer sets sync timeout; try-it steps 1/3. Fresh manual box argo+flux PASS; AppArmor red/green on real nodes (ka1h9v): --check names the denial on k3s v1.37.2. Check 3 waits for herb's full gate sets at 86f7e0fc0. Check 6 (Multi-Attach stop) is unit-tested only: a single-node local-path box cannot produce it.
Check 6 trigger: a node drained or cordoned while the db runs there, on attachable block storage (e.g. Hetzner CSI hcloud-volumes): the upgrader lands on another node and its db volumes fail to attach (Multi-Attach, FailedAttachVolume). k3s local-path cannot show it (PV node affinity: FailedScheduling). Box proof planned from private clone tmp/check6-tree (box statbus-k8s-check6 + one k3s agent + Hetzner CSI); blocked 2026-12-20 20:15 by Hetzner shared-core limit, waits for a free box.
Check 6 live (box statbus-k8s-check6 cx33 + k3s agent cx23, Hetzner CSI hcloud-volumes default): real failure is not Multi-Attach but FailedMount 'Resource busy' on ONE node: the db's read-only mount of upgrader-home beside the upgrader's read-write one. RED: cluster-setup at 1b0cbfc7 judged hcloud-volumes 'shares: yes' (its reader mounted rw), and install --k8s timed out after 30m without naming the class (tmp/check6-red-install-timeout.log, tmp/check6-red-events.txt). FIX 001b5636d: the reader mounts read-only like the db; install also reads FailedMount 'Resource busy'. GREEN: --check now says shares: no + fault naming hcloud-volumes and db.storageClass, exit 1 (tmp/check6-check-green.log); unit tests red/green tmp/check6-unit-{red,green}.log. Install-side live run waits for 001b5636d images. Also: 1b0cbfc71 check-object cleanup by label, 36dbe1337 kubectl stderr in errors, d0da3cec2/49f3d1344 defects 2/3.
check 6: Live on Hetzner (k3s server + agent, Hetzner CSI hcloud-volumes): at 001b5636d install --k8s stops: 'the statbus-upgrader pod cannot mount the db's volumes: StorageClass hcloud-volumes ... Set db.storageClass' (tmp/check6-green-install.log); cluster-setup --check names the same fault, exit 1 (tmp/check6-check-green.log). Red at 1b0cbfc7: check said shares yes, install timed out 30m unnamed (tmp/check6-red-install-timeout.log). The real failure is FailedMount 'Resource busy' on one node (db ro mount beside upgrader rw), fixed 001b5636d.
check 3: herb's full gate sets at 7996f129 (after 47bfe805c), every site prepared by site-up through sb k8s cluster-setup with no hand step: flux all 12 gates PASS (tmp/k8s-gate/summary-flux.txt, 20:39-22:16); argo all 12 PASS (summary-argo.txt 21:05-22:48 plus missing-images 20:41 and unsigned-target 20:50 in argo-missing-images-67e83bdd.log / argo-unsigned-target-77ff412b.log from the same set before its token-step rerun, now diagnosable via 36dbe1337). Site-admin install path proven on fresh argo+flux boxes at 001b5636 (tmp/sa-siteup-{argo,flux}.log, 4e1c69182).
Reflection (open, 2026-12-20, bat): The instructions held up. One gap: 'Agents share one checkout' never says how to tell whether another agent's long-running script is still active. My ps check missed herb's gate processes, so I landed a site-up change mid-run and killed a pid that may have been his. A rule to ask the owner of a run before touching shared scripts or pids, rather than inferring from ps, would have prevented both.
## History
- 2026-12-20T13:09 todo -> doing/active (take)
- 2026-12-20T15:03 doing/active -> doing/review (review)
- 2026-12-20T15:04 answered review, by snail, for bat (doing/review -> doing/active):
  > review by snail
  Not yet. Code and checks 2, 4, 5 look right (interactive transcript seen). Open: check 3 needs the full gate set green at the fixed harness (gate-site must empty the site repository when it removes a site; herb's site-up red at 86f7e0fc). Check 6 is unit-only: produce the real fault, e.g. a two-node manual box (second Hetzner server joined as k3s agent, db and upgrader forced apart, or a class whose volumes bind to one node) and show install --k8s naming the class and storageClass; if that is not feasible, say why and propose the nearest real check before ticking.
- 2026-12-20T15:04 answer 1 not delivered to bat: no jcode session named bat works in /Users/jhf/ssb/statbus_c; bat's session session_bat_1797790099779_407b8f7b12fcfde5 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T15:04 answer 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T15:15 bat read the answer: hug task note ydsefs "Check 6 trigger: a node drained or cordoned while the db runs there, on attachable block storage (e.g. Hetzner CSI hclo…"
- 2026-12-20T15:15 outcome 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T17:49 doing/active -> doing/review (review: bat ticked the last own check)
- 2026-12-20T17:49 review 2 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T18:03 answered review, by snail, for bat (doing/review -> doing/active):
  > review by snail
  looks right: reviewed cluster-setup (plan, ask, apply on yes, checks, send-back), the storage judgement (only sharing is a fault, size is reported, per L5), the read-only reader matching db.yaml, and the evidence per check including the real two-node Hetzner red/green for check 6. Open item outside this task: the argo 20:50 'make the StatBus administrator's token: exit status 1' during check 3's set, being diagnosed by herb on its own task.
- 2026-12-20T18:03 answer 2 not delivered to bat: no jcode session named bat works in /Users/jhf/ssb/statbus_c; bat's session session_bat_1797790099779_407b8f7b12fcfde5 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T18:03 answer 2 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T18:06 doing/active -> done (done); was doing_since: 2026-12-20T13:09
- 2026-12-20T18:06 bat read the answer: hug task done ydsefs
