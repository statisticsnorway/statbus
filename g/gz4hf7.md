---
id: gz4hf7
title: "Monitoring: /metrics in Prometheus format from the same reading as /monitor"
state: "doing"
type: feature
priority: ""
assignee: ["cricket"]
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-21
updated: 2026-12-21
doing_since: "2026-12-21T11:13"
stage: "active"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","cricket"]
---

## Goal
A Prometheus server scrapes /metrics on any StatBus site and sees the same checks /monitor reports, with their numbers.

## Purpose
Kubernetes sites usually run Prometheus; a blackbox probe of /monitor gives only up or down, no per-check history (owner 2026-12-21, design sheet Q6.1).

## Principle
One source: the upgrader writes monitor.prom next to monitor.json from the same Reading; Caddy serves it as a file like /monitor, on servers and Kubernetes alike. No exporter process, no second probe run.

## Details
cli/internal/monitor: Reading/Check hold status and Detail text; numbers (volume use, backup age, worker counts) sit only in Detail, so Check gains numeric values the probes already measure. Gauges: statbus_check_status{check} (0 ok,1 warning,2 critical,3 unknown), statbus_reading_timestamp_seconds (staleness), statbus_info{version}, plus the numbers. Caddy: handle /metrics in the three templates and the Kubernetes rendering, outside maintenance like /monitor. doc/monitoring.md gets a Prometheus section. Q6.1 records the decision once the owner agrees.

## Depends on

## Acceptance
- [ ] Unit test: a Reading renders to Prometheus text that promtool check metrics accepts, one statbus_check_status per check
- [ ] On a server and on a Kubernetes site, curl /metrics answers 200 text/plain with the same statuses as /monitor, also during maintenance

## Notes


## History
- 2026-12-21T11:13 todo -> doing/active (take)
