---
id: jyyebx
title: "k8s ingress NetworkPolicy: rest 3001 and db 5432 not cluster-wide"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzzj"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["rooster","hibiscus"]
done_at: "2026-12-22T11:07"
---

## Goal
Only StatBus's own pods reach rest and db in the namespace; PostgREST's admin port answers no pod at all.

## Purpose
owl's review 2026-12-21, tmp/k8s-review-findings.md finding 5: the chart has only egress policies, so any pod in the cluster reaches rest:3001 (admin) and db:5432; on a server the admin port is loopback.

## Principle
Mirror the server: admin loopback-equivalent, db and rest for the namespace only. First confirm what PostgREST's admin server answers (/live, /ready, /config?).

## Details
helm/statbus/templates/rest.yaml:36-44, networkpolicy.yaml. Needs a box (k3s flannel+kube-router enforces NetworkPolicy).

## Depends on

## Acceptance
- [x] On argo and flux: a pod in another namespace cannot reach rest:3000/3001 or db:5432; site, probes and gates still pass

## Notes

snail: PostgREST v16.6 admin port 3001 (local statbus-a-rest, read-only GETs): /live 200, /ready 200, /schema_cache 200, /metrics 200, /config 404. So a pod elsewhere in the cluster can read the schema cache and PostgREST's metrics, no secrets. Severity low-medium; db:5432 still needs a password. Needs a box for the policy itself.


RED on argo at cce5bd54 (chart without ingress policies), gate network-policy from 4550cad07: probe pod in ns k8s-gate-probe reaches app:3000 (control) and rest.statbus.svc:3000 is open, want timeout (tmp/k8s-gate/rooster-red-argo-network-policy.log). Policies in 4550cad07 helm/statbus/templates/networkpolicy.yaml.
check 1: argo+flux air-gap L1 at 42c9b38c (chart ea019b56a: db from rest/worker/proxy/upgrader/app; rest 3000 from proxy/upgrader; 3001 none): network-policy PASS on both (probe ns reaches app, blocked on rest 3000, admin 3001, db 5432; upgrader reaches rest+db, not 3001; rest ready, site 200), and all 13 other gates PASS (tmp/k8s-gate/summary-{argo,flux}-42c9b38c-full.txt, 15 PASS each). Red at cce5bd54: rest 3000 open. Boxes deleted (tmp/k8s-gate/rooster-servers-after-down.txt).
Reflection (open, 2026-12-22, rooster): The ticket said a blocked pod 'times out'; kube-router rejects, so the gate first asserted timeout and needed changing. The chart list of db clients missed app's wait-for-db init; only a full site-up showed it.
## History
- 2026-12-22T07:11 todo -> doing/active (take)
- 2026-12-22T07:12 handed to hibiscus: rooster's session went silent (last seen 2026-12-11 20:23)
- 2026-12-22T11:07 doing/active -> done (done); was doing_since: 2026-12-22T07:11
