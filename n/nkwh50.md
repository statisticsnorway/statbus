---
id: nkwh50
title: "Security releases: rebuild and scan images on a schedule"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-17
updated: 2026-12-17
---

## Goal
Every StatBus image is rebuilt on patched bases and scanned on a schedule; fixes reach sites as releases

## Purpose
Servers' unattended upgrades patch the host OS and Docker, not the container images; on Kubernetes the partner patches the nodes and every image is ours. Without our releases the images age with their CVEs on both runtimes

## Principle
One path for both runtimes: a patch is an ordinary signed release the upgrader installs; no in-place image mutation

## Details
Images: db, app, worker, proxy, statbus-sb, statbus-upgrader. Bases today: postgres/Dockerfile ubuntu:jammy, cli/Dockerfile.upgrader ubuntu:24.04 + golang 1.25.5, app node, postgrest, caddy. Images workflow has no schedule. Owner raised it 2026-12-17.

## Depends on

## Acceptance
- [ ] A scheduled CI run rebuilds every image and reports its scan
- [ ] A documented rule for when a scan finding becomes a patch release, and one such release delivered to a test site by its upgrader

## Notes
