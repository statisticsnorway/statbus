---
id: dzm6q6
title: "Postgres sizes its memory from the container's limit"
state: "dropped"
type: feature
priority: "high"
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzze"
created: 2026-12-02
updated: 2026-12-02
dropped_reason: "Owner 2026-12-02 20:59: not needed. On both runtimes one number (DB_MEM_LIMIT) drives both the container limit and the Postgres settings; on Kubernetes the chart's db.memory becomes that number (3rpv14 check 10). Reading the cgroup would change server startup for a case the design rules out."
dropped_at: "2026-12-02T20:59"
---

## Goal
Postgres memory settings follow the memory limit the container actually runs under, on servers and Kubernetes.

## Purpose
The configured size and the enforced limit must not drift; on Kubernetes the size came from the operator's laptop (N3 on 3rpv14).

## Principle
One source: the cgroup limit the kernel enforces. Fail clearly at start when no limit is set. Servers keep DB_MEM_LIMIT as the value compose sets as mem_limit.

## Details
Owner 2026-12-02 18:14. start-postgres.sh reads /sys/fs/cgroup/memory.max and derives the same settings it derives from DB_MEM_LIMIT today. Chart side (db.memory default 8Gi, 12Gi recommended for production, set as request and limit) stays on feat/k8s-prototype under 3rpv14.

## Depends on

## Acceptance
- [ ] On a server the derived Postgres settings are unchanged for each current DB_MEM_LIMIT
- [ ] A db container started without a memory limit refuses to start with a clear error

## Notes

For hibiscus (owner 2026-12-02 19:58): build on master; feat/k8s-prototype (3rpv14) rebases on it. Also FYI: e4wpqz harness fix landed on master as bb6eae09d.


## History
- 2026-12-02T20:59 todo -> dropped (drop)
