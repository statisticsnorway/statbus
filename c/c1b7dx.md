---
id: c1b7dx
title: "One upgrader: sb upgrade service drives Docker and Git through one apply"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
Servers and Kubernetes run one upgrader program, differing only in how a desired state is applied.

## Purpose
Owner principle 2026-12-02: one way, minimal differences. Two upgraders would need every recovery bug found and fixed twice and would drift apart.

## Principle
Servers keep working exactly as today until the refactor is proven: the Docker implementation reproduces today's behaviour byte for byte, under the full release gates. The separate Kubernetes upgrader (cli/internal/k8s) is deleted only when the Git implementation passes the k8s gates on both stacks.

## Details
sb upgrade service keeps its steps, marker, recovery, parking and UI trigger; apply = docker compose on a server, commit-push-wait on Kubernetes. Prerequisites on 3rpv14: commit-per-step Kubernetes upgrader proven on argo and flux, Compose apply prototype proven on the manual box. Decisions: hug notes on 3rpv14 2026-12-02 11:47-15:13; doc/design/kubernetes-helm-argo.md.

## Depends on

## Acceptance
- [ ] sb upgrade service calls one apply interface with a Docker and a Git implementation
- [ ] The release ladder and install-recovery scenarios pass on the refactored server upgrader
- [ ] The five test/k8s gates pass on argo and flux driven by sb upgrade service, and cli/internal/k8s holds no upgrade sequence of its own
- [ ] An upgrade scheduled from the web UI runs on a Kubernetes site

## Notes
