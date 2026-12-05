---
id: eqhs2j
title: "k8s: first start's db switch times out on a slow first boot"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-05
updated: 2026-12-05
---

## Goal
The pod's first start waits for a fresh database as long as a server's install does, so it never fails mid-install.

## Purpose
A first start that fails restarts the upgrader container and runs ./sb install again; a site from nothing crash-loops through partial installs before it serves, and a slower node could exhaust the supervisor's restart budget.

## Principle
Mirror the server's budgets: on a server EnsureDBUp gives docker compose up -d db 2 min to start the container and then waitForDBHealth 60 s for the database to answer. On Kubernetes GitRuntime.Apply waits for readiness inside the 2 min. Find the cause on a box before changing a budget; a longer budget only if the boot is legitimately slower.

## Details
Seen 2026-12-05 on the flux box 62.238.61.46 (cpx42, k3s), site from nothing at 45c2029e5 (the gates' failed-migration site-up, gates.sh e167dcd0). The statbus-upgrader container restarted twice; the previous log ends: 'first-start[15]: Error: start the database: docker compose up -d db: switch db on at 45c2029e: not applied within 2m0s (last: db: 0/1 ready <nil>): context deadline exceeded ()' then 'First start failed: ./sb install: 1/FAILURE'. db-0 had been 0/1 ready from 16:53:34 to 16:55:06. The third try installed and the gate passed. Saved: tmp/k8s-walk-0wf7wx/flux-upgrader-restart-previous-1700.log. Code: cli/internal/upgrade/exec.go EnsureDBUp (Apply Start db Recreate Timeout 2m, then waitForDBHealth 60s); cli/internal/k8s/runtime.go await. db.yaml: waits for ~/statbus/sb, then start-postgres; startupProbe pg_isready 10s x 90. Retries: one site from nothing on each box (17:14) and a 4-run flux loop (tmp/k8s-walk-0wf7wx/diag-loop-flux-*) to catch db-0's log when it happens.

## Depends on

## Acceptance
- [ ] A site from nothing whose db-0 is held not-ready past 2 min (simulated in a Go test of the k8s install's db start) installs without the upgrader container restarting
- [ ] The cause of the 2026-12-05 not-ready db-0 is recorded on this task from a box observation, or the task records that 4 site-ups did not reproduce it

## Notes
