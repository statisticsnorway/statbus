---
id: qm20wj
title: "k8s health reading: services, api and site probes are compose-only"
state: "doing"
type: feature
priority: ""
assignee: ["chicken"]
labels: []
rank: "zzzzzzzzzzzy"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
doing_with: "cdmzy6"
doing_since: "2026-12-20T15:25"
stage: "active"
model: "claude-opus-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["bird","chicken"]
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
- [x] Unit test, red before: k8s runtime supplies services/api/site probes
- [ ] On a box, a healthy site's /monitor reads ok for services, api and site, and stopping rest turns api critical

## Notes


check 1: 6eaa22f8e: TestServingProbesReadTheWorkloads (k8s), TestMonitorProbesTakeTheRuntimesServingProbes (upgrade), TestServicesCheckNamesTheServicesThatAreDown (monitor); red tmp/test-qm20wj-red.log (build failed: no ServingProbes/Down), green tmp/test-qm20wj-green.log (monitor, k8s, upgrade ok).
taking over from bird
handed over from bird (claude-opus-5) to chicken (claude-opus-5): bird stopped; chicken takes over
## History
- 2026-12-20T15:25 todo -> doing/active (take with cdmzy6)
