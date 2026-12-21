---
id: 4adjhc
title: "Registry-only release source for servers and Kubernetes"
state: todo
type: feature
priority: "low"
assignee: []
labels: []
rank: "zzzzzzzzzzsh"
created: 2026-12-03
updated: 2026-12-03
---

## Goal
Any StatBus site, Docker or Kubernetes, discovers, verifies and fetches upgrades from its own registry alone, with no GitHub access.

## Purpose
Owner 2026-12-03 08:52: air gap in principle for every site, one upgrader path; Kubernetes-only source rejected (two release paths).

## Principle
Build only when a site with a registry but no Git host asks (owner 2026-12-21: the Git mirror makes it diminishing returns). Then statbus-git: one image holding a git clone, fetched like origin.

## Details
Design: doc/design/registry-only-release.md. Direction (owner 2026-12-21): a statbus-git image carries a bare git clone of StatBus (tags and signed commits); the upgrader pulls it through the site registry and fetches from it instead of github.com, so checkout, channels, discovery and git verify-commit stay as they are. Same path on servers and Kubernetes. Superseded: statbus-source tree image, image-digest SSH signatures, tags/list discovery, manifest annotations. Today the Git mirror (cdmzy6, STATBUS_REPOSITORY) takes a Kubernetes site off github.com; a server sets no STATBUS_REPOSITORY and still fetches from GitHub.

## Depends on

## Acceptance
- [ ] A Docker server and a Kubernetes site each upgrade with egress to their registry only (GitHub blocked), signature verified

## Notes
