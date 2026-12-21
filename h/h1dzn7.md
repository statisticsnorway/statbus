---
id: h1dzn7
title: "k8s cluster-setup: diagnose 'make the administrator's token: exit status 1'"
state: "doing"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzt"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
doing_since: "2026-12-20T18:03"
stage: "review"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["herb","snail"]
review_by: "hibiscus"
review_since: "2026-12-20T20:02"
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
- [x] The failure is reproduced with kubectl's stderr and its cause recorded
- [x] A test fails before the fix and passes after (tmp/<id>-*-{red,green}.log)
- [x] A loop of fresh re-sites on a box passes with no token failure

## Notes


Not reproduced: 30/30 fresh re-sites pass on the manual box (stack argo) at 2ac7ee65 with kubectl stderr shown: 20 plain (tmp/h1dzn7-loop1.log, tries tmp/h1dzn7-try-*.log), 10 forcing Argo CD's controller restart (tmp/h1dzn7-loop2.log). argo box k3s journal at the failure (tmp/h1dzn7-argo-k3s-journal.log): old namespace gone 20:50:40, check pods 20:51:21-35, token call ~20:51:35, no API-side error logged. Unique trait of the failing run: it alone found argocd-cmd-params-cm without the sync timeout and restarted the controller, so something changed the argo box between 20:49 and 20:50Z (asked bat whether a concurrent run touched it). Hypotheses refuted: namespace Terminating (log says created; journal shows deletion done 51 s earlier), check-pod timing and controller restart (30 tries).
Possible cause (snail): nothing stops two agents running site-up/gates/stack/rebuild on one box at once, and k8s-box stack/rebuild reset argocd-cmd-params-cm, matching the missing sync timeout at 20:50. Exclusive box claim filed as its own task.
Exclusive box claim landed (j2bceg, eae1076b): a concurrent box-changing job is now refused naming its holder. Whether cp-repro (bat, 20:44-20:47Z) hit the argo box is being checked by snail/bat.
New fact (tmp/h1dzn7-argo-cm.log): on the argo box (5.222.122.182) argocd-cmd-params-cm still holds controller.sync.timeout.seconds=3600, last written 17:03:36Z (kubectl-patch, provisioning), and argocd-application-controller was last restarted 17:03:36Z (controllerrevision 2, pod since 17:03:37Z). Yet the 20:50 site-up's cluster-setup planned that ConfigMap and printed 'statefulset.apps/argocd-application-controller restarted'. So part of that run's kubectl calls reached another cluster, one with Argo CD and no sync timeout, while its check pods ran on argo (k3s journal, pvc-657850df). bat's check6 box, a fresh argo-stack cluster created 20:49:10Z whose up finished 20:51:51Z, fits. ServiceAccount made on one cluster and token asked on the other would give exactly this failure. Open: how 127.0.0.1:16443 / tmp/statbus-k8s-argo/kubeconfig could reach check6. j2bceg's per-box claim would not stop this cross-wiring (two different boxes).
check 2: 7a27e53b1: argoSettings red/green tmp/h1dzn7-argoread-{red,green}.log. 93993c919: free_box_ports red (old free_ports killed another box's tunnel) tmp/h1dzn7-tunnelports-red.log, green tmp/h1dzn7-tunnelports-green.log
Cause (inferred, not reproduced in 30 re-sites): argo box settings unchanged since 17:03:36Z, so the 20:50 run's kubectl reached another cluster during bat's check6 up (20:49:10-20:51:51Z); old free_ports killed any ssh on the flavour ports. Fixed by 93993c919; 7a27e53b1 makes a non-NotFound read stop instead of passing as unset. Bat's flavour/port answer still pending. Check 3 needs a box loop on a box I own.
a3e7ba7cd: same rule at the other reads (Traefik addresses, HelmChartConfig in --check, --check sync timeout, API endpoints for send-back): NotFound/empty is absent, any other error stops or is a 'could not read X: <kubectl>' fault. Red tmp/h1dzn7-optreads-red.log, green tmp/h1dzn7-optreads-green.log. CI: 93993c919 green; 7a27e53b1 app build cancelled (superseded), Images green.
bat: check6 was stack flux (no Argo CD), API 127.0.0.1:46443 (moved ports), own kubeconfig only. So it was not the 'other Argo CD cluster', and the cross-cluster source at 20:50 remains unidentified (tree deleted, no proof either way about 16443). CI a3e7ba7cd: Images green, app build cancelled by bat's next push 2ec94c06f (in progress, includes my commits).
CORRECTION: the 20:50 run's log (tmp/7xqqtt-argo-siteup-token.log) shows Plan: 9 objects, no sync-timeout step, no controller restart; the restart I cited came from my own restart-tries / box-up logs, not that run. So the run found the timeout set on argo and the other-cluster theory falls. Working lead (snail): a transient failure of the argo tunnel at the token call, e.g. a refresh that judges the tunnel dead (UI port-forward dropped) and frees the ports under an in-flight kubectl.
Waiting: tunnel-parts fix (tmp/h1dzn7-tunnel-parts.patch) is uncommitted until chicken's argo/flux runs finish (a few hours, he will DM). Red/green and the check-3 loop wait for bat to hand over the manual box after his try-it walkthrough.
Cause reproduced on the manual box (argo stack, 204.168.237.57), with the current ops/k8s-box.sh: a kubectl loop ran through the API tunnel, the box's Argo UI port-forward was killed (it also drops on its own), then 'ops/k8s-box.sh manual env' ran. 17 of 38 calls got 'The connection to the server 127.0.0.1:36443 was refused' (tmp/h1dzn7-tunnel-red.log). The refresh judged the tunnel dead because the UI forward was dead, then killed the whole session and freed the API port. With tmp/h1dzn7-tunnel-parts.patch (API and UI in separate windows, each with its own ssh), the same run gave 0 of 25 failed, and the old one-window session moved to api+ui (tmp/h1dzn7-tunnel-green.log). Any agent's or gate's argo command at 20:51 could have cut the run's token call this way.
check 1: Reproduced on the manual box (argo stack): a tunnel refresh (ops/k8s-box.sh manual env) while the Argo UI port-forward was dead killed the whole tunnel, and 17/38 kubectl calls got 'connection to the server 127.0.0.1:36443 was refused' (tmp/h1dzn7-tunnel-red.log). That is the 20:50 token call's failure: any argo command run by another agent or gate then cut the in-flight run.
check 3: 15/15 fresh re-sites passed (cluster-setup at dcd0c407c with the tunnel-parts patch), while the UI forward was killed and the tunnel refreshed every 40 s, 22 times (tmp/h1dzn7-loop3.log, tries tmp/h1dzn7-try3-*.log). test/k8s/tunnel-refresh-test.sh: red 16/34 refused (tmp/h1dzn7-refreshtest-red.log), green 0/25 with the API ssh kept (tmp/h1dzn7-refreshtest-green.log). Manual box deleted.
Remaining: commit tmp/h1dzn7-tunnel-parts.patch + test/k8s/tunnel-refresh-test.sh after chicken's go-ahead (his argo/flux runs), then chicken brings his tunnels up fresh.
handed over from herb (claude-opus-5) to snail (claude-opus-5-5): worker session ended; snail landed the remaining commit and closes it
snail: patch + test committed as 8593e19ff (rebased); proven by herb on the manual box.
snail: 8593e19ff carried through tonight's full gate set at cce5bd545 on argo and flux (13/13 each, gate-mirror on both), all over the split tunnel; no refused kubectl call.
## History
- 2026-12-20T18:03 todo -> doing/active (take)
- 2026-12-20T18:55 doing/depends -> doing/active (dependency j2bceg)
- 2026-12-20T20:02 doing/active -> doing/review (review: herb ticked the last own check)
- 2026-12-20T20:02 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
