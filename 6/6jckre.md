---
id: 6jckre
title: "Kubernetes: role-password sync has no runner in the pod"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzz3"
created: 2026-12-05
updated: 2026-12-05
parent: "3rpv14"
---

## Goal
The upgrader on Kubernetes keeps the database login-role passwords equal to .env, as it does on a server.

## Purpose
dbroles.SyncProject runs psql through docker compose exec in the db container (local socket, admin trusted); the statbus-upgrader pod has no docker, so the check is skipped with a warning and drifted passwords are never repaired on Kubernetes.

## Principle
One code path: the runtime supplies how to reach the db's local socket (Compose exec on a server, the Kubernetes exec API on db-0 in the pod); no fallback that silently skips.

## Details
Seen on the 0wf7wx argo walk 2026-12-04 23:51: './sb install' printed 'Could not compare the database role passwords with .env (connecting anyway): read database role passwords: psql in the db container: exec: "docker": executable file not found in $PATH'. Code: cli/internal/dbroles/dbroles.go DockerPsql, cli/internal/upgrade/exec.go syncRolePasswordsBeforeConnect. Needs pods/exec on db in the upgrader Role.

## Depends on

- 0wf7wx
## Acceptance
- [ ] On a Kubernetes site whose app-role password was changed in the database, ./sb install in the statbus-upgrader pod reports the repair and the role's password equals .env.credentials afterwards

## Notes

Seen again 2026-12-17 16:39 on flux (24f5e1d6, master merged): the upgrade service's boot after a rollback logged the same docker-not-found line.
