---
id: qm20wj
title: "k8s health reading: services, api and site probes are compose-only"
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
On Kubernetes /monitor measures services, API and site as the cluster runs them, reading ok on a healthy site.

## Purpose
On the manual box a healthy site (auth_status 200) reads services unknown 'not measured', api critical 'API not ready', site critical 'site did not answer', overall unknown: the reading cries wolf and hides real faults.

## Principle
Same pattern as p9j6fy: the Runtime supplies the probe where docker compose is not the platform; docker keeps its probes.

## Details
DefaultProbes (cli/internal/monitor/probes.go) uses ComposeServicesProbe, PostgRESTReadyProbe, SiteProbe; Service.monitorProbes overrides only Disk. Evidence tmp/p9j6fy-monitor-full.json (manual box 2026-12-20, afd47f3a).

## Depends on

## Acceptance
- [ ] Unit test, red before: k8s runtime supplies services/api/site probes
- [ ] On a box, a healthy site's /monitor reads ok for services, api and site, and stopping rest turns api critical

## Notes
