---
id: gz4hf7
title: "Monitoring: /metrics in Prometheus format from the same reading as /monitor"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzz5"
created: 2026-12-21
updated: 2026-12-21
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","cricket","hibiscus"]
done_at: "2026-12-22T15:09"
---

## Goal
A Prometheus server scrapes /metrics on any StatBus site and sees the same checks /monitor reports, with their numbers.

## Purpose
Kubernetes sites usually run Prometheus; a blackbox probe of /monitor gives only up or down, no per-check history (owner 2026-12-21, design sheet Q6.1).

## Principle
One source: the upgrader writes monitor.prom next to monitor.json from the same Reading; Caddy serves it as a file like /monitor, on servers and Kubernetes alike. No exporter process, no second probe run.

## Details
cli/internal/monitor: Reading/Check hold status and Detail text; numbers (volume use, backup age, worker counts) sit only in Detail, so Check gains numeric values the probes already measure. Gauges: statbus_check_status{check} (0 ok,1 warning,2 critical,3 unknown), statbus_reading_timestamp_seconds (staleness), statbus_info{version}, plus the numbers. Caddy: handle /metrics in the three templates and the Kubernetes rendering, outside maintenance like /monitor. doc/monitoring.md gets a Prometheus section.

## Depends on

## Acceptance
- [x] Unit test: a Reading renders to Prometheus text that client_golang's promlint (run offline, tmp/gz4hf7-promlint-green.log) accepts, one statbus_check_status per check
- [x] On a server, curl /metrics answers 200 text/plain with the statuses of /monitor and the numbers its details name, also during maintenance
- [x] On a Kubernetes site, curl /metrics answers 200 text/plain with the statuses of /monitor and the numbers its details name, also during maintenance
- [x] [Owner] Q6.1 in doc/design/kubernetes-helm-argo.md records, dated, whether StatBus promises /metrics alongside /monitor, or /monitor only by reverting the /metrics commits

## Notes


check 1: a799cdcc0: prom_test.go TestRenderPrometheus* red (tmp/gz4hf7-red-render.log, undefined RenderPrometheus) then green (tmp/gz4hf7-green-render.log); one statbus_check_status per check asserted; promtool check metrics core (client_golang promlint, offline since proxy.golang.org EOF) first flagged 3 unit/suffix problems (tmp/gz4hf7-promlint.log), fixed to base units, now 'no problems' (tmp/gz4hf7-promlint-green.log)


Commits on feat/k8s-prototype: 2ad4c5361 (monitor.prom from the same Reading, Check.Values json:"-"), 55e486e0f (Caddy /metrics in private/standalone/development, outside @maintenance), f7dda058a (doc/monitoring.md Prometheus section). Check 2 server half PROVEN locally: statbus-proxy:dfd74fa1 image running the standalone template's own /monitor../metrics..@maintenance blocks over a WriteReading-written maint dir: /metrics 200 'text/plain; version=0.0.4; charset=utf-8', statbus_check_status equals /monitor's 7 statuses, with maintenance 'active' / is 503, /monitor 503 (critical reading), /metrics 200 with numbers (tmp/gz4hf7-local-caddy.log). Kubernetes half OPEN: no remote boxes while owner travels; k8s.SiteFiles ships the same generated caddy/config into ConfigMap statbus-caddy-config, so the route comes with the templates, still to be curled on a k8s site. Metric names lint clean with client_golang promlint (promtool's check, offline): base units bytes/seconds, services_required not _total. Numbers are absent during an upgrade (UpgradingReading is rebuilt from monitor.json, which omits Values). Tests: tmp/gz4hf7-go-test.log (monitor, config, upgrade, k8s, cmd ok).
snail review: looks right. One Reading feeds monitor.json and monitor.prom (Check.Values, json:"-"); /metrics outside @maintenance on all three templates, Kubernetes via SiteFiles; monitor and config tests ok at f7dda058a. Kubernetes half of check 2 waits for a box (owner traveling).
check 2 server: ec35be7ec adds assert_metrics_match_monitor to the smoke's 0-happy-upgrade (upgraded box, and inside assert_maintenance_page_serves with the marker present): /metrics 200 text/plain, same checked_at/version, statbus_check_status per /monitor check, and the numbers its details name. Offline red/green: tests/metrics-match-monitor-test.sh passes the upgrader's pair and fails naming the difference for no route (503 text/html, as before 55e486e0f), a missing check, a wrong number, another minute (tmp/gz4hf7-smoke-assert-local.log). Smoke dispatch at 4550cad07 pending its Images run.
check 3 RED on argo at cce5bd54 (before /metrics route): gate metrics (151ceea46 test/k8s/run.sh) fails 'serving: /metrics answers 307' (tmp/k8s-gate/rooster-red-argo-metrics.log). Green run follows at the pushed commit.
check 2: Test Smoke run 51043979416 at 4550cad07 (0-happy-upgrade, FROM v2026.12.2-rc.05, LXD fleet VM reaped by the workflow) status completed, conclusion success: after the upgrade '/metrics HTTP 200 text/plain; version=0.0.4; charset=utf-8; 16 series equal /monitor's statuses and the numbers its details name', and the same with the maintenance marker present (/ and /login 503, /monitor 503 critical). Assertion ec35be7ec in every smoke run; red offline: tests/metrics-match-monitor-test.sh fails naming the difference for no route (503 text/html as before 55e486e0f), a missing check, a wrong number, another minute (tmp/gz4hf7-smoke-assert-local.log).
snail verified check 2: run 51043979416 log shows '/metrics after the upgrade' and '/metrics during maintenance' both 200 text/plain, 16 series equal /monitor; tests/metrics-match-monitor-test.sh PASS locally (harness-selftest runs on master only, so first CI run is at landing).
check 3: metrics gate (test/k8s/run.sh, 55aca5fed) PASS on argo and flux air-gap at 42c9b38c: /metrics 200 'text/plain; version=0.0.4', statbus_check_status equals /monitor's statuses from the same reading (timestamp), services N/M and volume count match /monitor's details, serving and with maintenance/active (site 503). Red at cce5bd54: /metrics 307. Logs tmp/k8s-gate/{argo,flux}-metrics-42c9b38c.log, tmp/k8s-gate/rooster-red-argo-metrics.log
check 4: Owner 2026-12-22 in chat: yes, promise /metrics alongside /monitor; recorded, dated, in doc/design/kubernetes-helm-argo.md Q6.1 (55a729619)
## History
- 2026-12-21T11:13 todo -> doing/active (take)
- 2026-12-21T18:25 handed to hibiscus: cricket's session ended (closed 2026-12-21 12:22)
- 2026-12-22T15:09 doing/active -> done (done); was doing_since: 2026-12-21T11:13
