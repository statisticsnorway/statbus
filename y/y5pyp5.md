---
id: y5pyp5
title: "k8s: rest's liveness kills it while its first db connect hangs"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzf"
created: 2026-12-16
updated: 2026-12-16
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-16T19:20"
---

## Goal
rest on Kubernetes reaches serving on a first install without a restart, as on a server where it starts after db is healthy

## Purpose
gate-site.sh fails a site whose pods restarted while installing; a restart during install is noise operators read as a fault

## Principle
k8s mirrors the server's semantics: order rest after db or bound the connect, not loosen the probe to hide it

## Details
Seen 2026-12-16 16:49-16:52 on argo (site from nothing at f4b9db222, evidence tmp/k8s-gate/site-argo-20261216T164443/): rest started 16:49:50 before db served; its first connection to the db Service hung on TCP connect ("Operation timed out" at 16:52:03, ~133 s, the kernel's SYN retry limit). /live answered 500 meanwhile; the liveness probe (period 20 s x failureThreshold 6 = 120 s) killed it at 16:51:48. The restarted container came up clean. Flux in the same minute: no restart. A server starts rest only after db is healthy (compose), so it never waits on a connect to a db that is not there.

## Depends on

## Acceptance
- [x] A site from nothing on both flavours installs with zero pod restarts, rest included, in repeated runs
- [x] A test red before and green after the change (e.g. db unavailable for >120 s at rest start: no restart)

## Notes


check 1: 488292e8f (wait-for-db init container on rest/app/worker): 6 sites from nothing, argo and flux, zero pod restarts (tmp/k8s-gate/site-*-20261216T175*/restarts.txt and gates.sh@12728a9c's four site-ups, gate-site fails on any restart)
check 2: Red before: rest restarted once in 3 of 4 sites from nothing at f4b9db22/388562c9 (restarts.txt in tmp/k8s-gate/site-argo-20261216T164443, site-*-20261216T172431; previous log shows the 133 s hung connect and liveness kill). Green after: 6 of 6 sites at 488292e8 with zero restarts; the rest pod's events show the init container start, then rest ~40 s later
## History
- 2026-12-16T19:20 todo -> doing/active (take)
- 2026-12-16T19:20 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-16T19:20 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_c
- 2026-12-16T19:20 doing/review -> done (done); was doing_since: 2026-12-16T19:20; review_by: rabbit; review_since: 2026-12-16T19:20
