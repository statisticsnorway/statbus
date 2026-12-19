---
id: 6jckre
title: "Kubernetes: role-password sync has no runner in the pod"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzw3"
created: 2026-12-05
updated: 2026-12-05
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-18T01:49"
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

Fix cf4c8d710. The Runtime has AdminPsql() (dbroles.Runner). The server uses dbroles.DockerPsql. The pod uses Kube.Exec into db-0's db container over the API's websocket exec, with the same psql flags. The Role grants pods/exec on db-0 only. The daemon's boot and the pod's ./sb install both sync through it. Go tests: TestGitRuntimeAdminPsqlExecsInDBPod and TestSyncRolePasswordsRunsThroughTheRuntime.

Red before the fix: on argo at 83d96db7 (2026-12-17 23:44), drifted-role-password failed. The pod's install could not run psql ("docker": executable file not found). The selftest's red fake is install-no-sync.

check 1: drifted-role-password PASS on flux 03:50 and argo 04:01 at 7ba3a9f2 (2026-12-18, scripts 0d9b765d, each on a site from nothing). ./sb install in the statbus-upgrader pod reported making authenticator's password equal to .env again. The full server ladder is green at 99fdbf979.
Reflection (open, 2026-12-18, snail): nothing: the instructions covered it. The tick waited for its blocker 0wf7wx, as hug requires.
## History
- 2026-12-18T01:49 todo -> doing/active (take)
- 2026-12-18T01:49 doing/active -> done (done); was doing_since: 2026-12-18T01:49
