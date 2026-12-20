---
id: jrz33w
title: "Non-root pods for Kubernetes 'restricted' clusters, only if a site asks"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzd"
created: 2026-12-19
updated: 2026-12-19
parent: ""
---

## Goal
StatBus runs on a cluster that refuses root pods, built when a site's cluster is one of those named in Details.

## Purpose
No site needs it today (the partner's namespace enforces no Pod Security level). It becomes needed exactly when a site's cluster refuses root pods; the cluster-admin checklist asks which level it enforces, so we learn it before installing.

## Principle
Do nothing until a site asks. Then one change for both runtimes, since Compose and Kubernetes share the images; master work through hibiscus.

## Details
When it is needed (checked 2026-12-20): (1) OpenShift/OKD 4.11 and later: every pod gets SCC restricted-v2 (restricted-v3 on new 4.22 installs), which runs it under a random UID from the namespace's range, drops all capabilities except NET_BIND_SERVICE on request; images must work under any UID. (2) RKE2 started with profile: cis: Pod Security 'restricted' in every namespace except system ones; without the profile RKE2 enforces nothing. (3) Any cluster whose admin labels the namespace pod-security.kubernetes.io/enforce=restricted. Not needed: vanilla Kubernetes, k3s, EKS, AKS, GKE Standard (no level enforced by default); GKE Autopilot (allows root, runAsUser 0); Talos (enforces 'baseline', which allows root). Separate, smaller case: 'baseline' forbids AppArmor Unconfined, which our Ubuntu 26.04 nodes need for db, upgrader, app and worker (values appArmorProfiles); a baseline cluster without AppArmor (Talos) or with nodes where RuntimeDefault suffices is fine. Today the chart declares runAsNonRoot, allowPrivilegeEscalation false and drop ALL only for the egress proxy (seccomp RuntimeDefault on every pod). app (nextjs), worker (crystal), upgrader (statbus), egress (10001) and PostgREST already run as non-root. Caddy runs as root: as a non-root user it needs NET_BIND_SERVICE for 80/443 (allowed by restricted and restricted-v2); 5432 is above 1024 and needs nothing. The db starts as root and switches to postgres; it would start as postgres directly. Existing servers: files owned by root (Caddy's data, certificates) need new ownership in the introducing upgrade. Proof: ops/k8s-box.sh labels the namespace enforce=restricted and the full gates pass.

## Depends on

## Acceptance
- [ ] ~~Every StatBus pod is admitted in a namespace with pod-security.kubernetes.io/enforce=restricted and the full k8s gates pass there~~ (not relevant: duplicate of 4 (set --accept appended), snail, 2026-12-20)
- [ ] ~~Compose servers upgrade to the non-root images with the ladder green (smoke, fleet, arcs)~~ (not relevant: duplicate of 5 (set --accept appended), snail, 2026-12-20)
- [ ] [Owner] A site has asked: its cluster is one named in Details, recorded in Notes; until then the task stays unstarted
- [ ] Every StatBus pod is admitted in a namespace with pod-security.kubernetes.io/enforce=restricted and the full k8s gates pass there
- [ ] Compose servers upgrade to the non-root images with the ladder green (smoke, fleet, arcs)

## Notes

Not under epic 3rpv14: built only if a site asks (owner 2026-12-20), so it must not hold the epic open.
