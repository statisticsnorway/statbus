---
id: cdmzy6
title: "k8s: a site can fetch StatBus source from its own Git mirror"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzy"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
---

## Goal
A site sets upgrader.statbusRepository to its own Git mirror and installs and upgrades with no traffic to github.com.

## Purpose
Owner 2026-12-20: air gap level 1 is the target; anonymous GitHub fetches may be refused (traffic protections, 2026-09), a site mirror removes that risk without level 2.

## Principle
Use what exists: STATBUS_REPOSITORY sets the first clone and so origin; signed-target checks make a mirror safe. Test with Soft Serve already on the boxes, no new Git server.

## Details
Boxes run charmcli/soft-serve v0.12.4 (ops/k8s/soft-serve.yaml, anon no-access). Mirror: soft repo import --mirror statbus https://github.com/statisticsnorway/statbus.git, synced by its mirror_pull job. Upgrader clones over HTTP 23232: anon-access read-only, site.git kept private. Gate blocks github.com egress from the namespace.

## Depends on

## Acceptance
- [ ] A k8s gate with github.com blocked for the namespace: install from the Soft Serve mirror succeeds, then an upgrade to a newer tag pushed to the mirror succeeds
- [ ] doc/kubernetes-cluster-admin.md has a short optional section: mirror our repository, set upgrader.statbusRepository

## Notes
