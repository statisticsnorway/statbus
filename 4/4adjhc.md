---
id: 4adjhc
title: "Registry-only release source for servers and Kubernetes"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzg"
created: 2026-12-03
updated: 2026-12-03
---

## Goal
Any StatBus site, Docker or Kubernetes, discovers, verifies and fetches upgrades from its own registry alone, with no GitHub access.

## Purpose
Owner 2026-12-03 08:52: air gap in principle for every site, one upgrader path; Kubernetes-only source rejected (two release paths).

## Principle
One release source logic for both runtimes; same SSH signer trust as git verify-commit; servers' checkout files come from images too; done on master after the current release work, then rebased onto the k8s branch.

## Details
Design input: doc/design/registry-only-release.md (guppy, on feat/k8s-prototype), whose Kubernetes-only recommendation is superseded. Items: release tags on images, revision annotation, signature as OCI referrer or sha256-<digest> tag (ghcr has no referrers API), manifest, sb binary, chart, server compose/Caddy/migrations from images. Harbor tags/list lists upstream, Zot only cached.

## Depends on

## Acceptance
- [ ] A Docker server and a Kubernetes site each upgrade with egress to their registry only (GitHub blocked), signature verified

## Notes
