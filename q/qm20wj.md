---
id: qm20wj
title: "k8s health reading: services, api and site probes are compose-only"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzo"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["bird","chicken","snail"]
done_at: "2026-12-20T23:58"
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
- [x] On a box, a healthy site's /monitor reads ok for services, api and site, and stopping rest turns api critical

## Notes


check 1: 6eaa22f8e: TestServingProbesReadTheWorkloads (k8s), TestMonitorProbesTakeTheRuntimesServingProbes (upgrade), TestServicesCheckNamesTheServicesThatAreDown (monitor); red tmp/test-qm20wj-red.log (build failed: no ServingProbes/Down), green tmp/test-qm20wj-green.log (monitor, k8s, upgrade ok).
taking over from bird
handed over from bird (claude-opus-5) to chicken (claude-opus-5): bird stopped; chicken takes over
On-box at FROM d497782ce (after gate-mirror): healthy /monitor ok with services/api/site ok on argo and flux (tmp/qm20wj-{argo,flux}-healthy.json); app scaled to 0 -> services critical 'down: app' on flux and argo (argo with Argo CD selfHeal paused for the read; selfHeal restores app in 1s: tmp/chicken/qm20wj-argo.out vs qm20wj-argo2.out). Check 2's 'stop rest -> api critical' still to run after the final gate set.
check 2: argo and flux at FROM c6bd3e2e after the final gate set: healthy /monitor ok with services/api/site ok (tmp/qm20wj-{argo,flux}-healthy.json); rest scaled to 0 -> api critical 'API not ready' and services critical 'down: rest' (tmp/chicken/qm20wj-rest-{argo,flux}.out, tmp/chicken/qm20wj-*-rest-stopped.json); argo read with Argo CD selfHeal paused, restored after
handed over from chicken (claude-opus-5) to snail (claude-opus-5-5): worker session ended; snail reviewed it (looks right) and closes it
## History
- 2026-12-20T15:25 todo -> doing/active (take with cdmzy6)
- 2026-12-20T22:33 doing/active -> doing/review (review: chicken ticked the last own check)
- 2026-12-20T22:33 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T22:40 answered review, by snail, for chicken (doing/review -> doing/active):
  > review by snail
  looks right: ServingProbes gives the k8s runtime pod readiness, rest ready on its Service and the site via the proxy Service; services check names what is down on both platforms; box proof: healthy ok, app stopped -> 'down: app', rest stopped -> api critical, on argo and flux.
- 2026-12-20T22:40 answer 1 not delivered to chicken: no jcode session named chicken works in /Users/jhf/ssb/statbus_c; chicken's session session_chicken_1797807500095_d8c9e3ea84fcd95a in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T22:40 answer 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T23:58 doing/active -> done (done); was doing_since: 2026-12-20T15:25; doing_with: cdmzy6
