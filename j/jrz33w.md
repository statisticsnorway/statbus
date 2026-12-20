---
id: jrz33w
title: "Non-root pods for Kubernetes 'restricted' clusters, only if a site asks"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzv"
created: 2026-12-19
updated: 2026-12-19
parent: ""
---

## Goal
StatBus runs in a namespace enforcing Pod Security 'restricted' (OpenShift, GKE Autopilot), built only when a site asks for it.

## Purpose
Some shared clusters refuse root pods; no site has asked, and our partner's namespace enforces no Pod Security level (owner, 2026-12-20: separate task, if ever; design L7).

## Principle
Do nothing until a site asks. Then one change for both runtimes, since Compose and Kubernetes share the images; master work through hibiscus.

## Details
Today the chart declares runAsNonRoot, allowPrivilegeEscalation false and drop ALL only for the egress proxy (seccomp RuntimeDefault is on every pod). app (nextjs), worker (crystal), upgrader (statbus), egress (10001) and PostgREST already run as non-root. Caddy runs as root: as a non-root user it needs NET_BIND_SERVICE for 80/443 (allowed by restricted); 5432 is above 1024 and needs nothing. The db starts as root and gosu's to postgres; it would start as postgres directly. Existing servers: files owned by root (Caddy's data, certificates) need new ownership in the introducing upgrade. OpenShift additionally assigns a random UID. Proof: ops/k8s-box.sh labels the namespace pod-security.kubernetes.io/enforce=restricted and the full gates pass.

## Depends on

## Acceptance
- [ ] Every StatBus pod is admitted in a namespace with pod-security.kubernetes.io/enforce=restricted and the full k8s gates pass there
- [ ] Compose servers upgrade to the non-root images with the ladder green (smoke, fleet, arcs)

## Notes

Not under epic 3rpv14: built only if a site asks (owner 2026-12-20), so it must not hold the epic open.
