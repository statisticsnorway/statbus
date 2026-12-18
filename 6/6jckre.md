---
id: 6jckre
title: "Kubernetes: role-password sync has no runner in the pod"
state: "doing"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzz3"
created: 2026-12-05
updated: 2026-12-05
parent: "3rpv14"
doing_since: "2026-12-18T01:49"
stage: "active"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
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
- [x] On a Kubernetes site whose app-role password was changed in the database, ./sb install in the statbus-upgrader pod reports the repair and the role's password equals .env.credentials afterwards

## Notes

Seen again 2026-12-17 16:39 on flux (24f5e1d6, master merged): the upgrade service's boot after a rollback logged the same docker-not-found line.

Plan (snail 12-17 22:32): Runtime gains AdminPsql() dbroles.Runner. Server: dbroles.DockerPsql. Pod: Kube.Exec over the API's websocket exec (v5.channel.k8s.io) into db-0, container db, same psql flags, SQL on stdin; Role grants pods/exec on db-0 only. Daemon boot and the pod's ./sb install (before migrations, as on a server after db health) both sync through it. Red/green: Go tests with a fake websocket API server; box proof per acceptance 1.

RED 2026-12-17 23:44 on argo, site at 83d96db7 (before the fix), run.sh@ab270737 drifted-role-password: FAIL './sb install did not report repairing authenticator's password'; the pod's install logged 'Could not compare the database role passwords with .env (connecting anyway): ... exec: "docker": executable file not found in $PATH'. Log tmp/k8s-gate/argo-drifted-role-password-83d96db7.log. Selftest 14/14 incl. red fake install-no-sync. Go: TestGitRuntimeAdminPsqlExecsInDBPod, TestSyncRolePasswordsRunsThroughTheRuntime.

Acceptance 1 evidence (tick when 0wf7wx, its blocker, is done): GREEN 2026-12-17 23:49 on flux, site from nothing at ab270737 (the fix, cf4c8d710): run.sh drifted-role-password PASS. ./sb install in the statbus-upgrader pod printed 'The database held older passwords for authenticator; they now match .env.credentials.' right after the db start, authenticator then logs in over TCP with the .env password, site serves, no 'Could not compare' in the upgrader log. RED before it at 83d96db7 on argo (23:44, see note). Log tmp/k8s-gate/flux-drifted-role-password-ab270737.log.

check 1: drifted-role-password PASS on flux 03:50 and argo 04:01 at 7ba3a9f2 (2026-12-18, scripts 0d9b765d, each on a site from nothing): ./sb install in the statbus-upgrader pod reported making authenticator's password equal to .env again. Red before the fix at 83d96db7 on argo (2026-12-17 23:44). Go tests: TestGitRuntimeAdminPsqlExecsInDBPod, TestSyncRolePasswordsRunsThroughTheRuntime. The full server ladder is green at 99fdbf979.


## History
- 2026-12-18T01:49 todo -> doing/active (take)
