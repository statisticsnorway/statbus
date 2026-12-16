---
id: q2bfs4
title: "v2026.12.1 upgrade logs 'column t.queue does not exist' while stopping services"
state: "doing"
type: feature
priority: ""
assignee: ["slot-d-worker"]
labels: []
group: ""
rank: "zzzzzzzzzzzs"
created: 2026-12-05
updated: 2026-12-05
doing_since: "2026-12-16T15:16"
doing_with: "13jcq7"
stage: "active"
model: "claude-opus-5-5"
branch: "upgrade-actor"
worktree: "/Users/jhf/ssb/statbus_d"
---

## Goal
Stopping services during an upgrade reads the worker's running work without an error, on every release that ships the reader.

## Purpose
On a guest (manual-ua2, 2026-12-05) upgrading v2026.12.1 to e9672cc1d with ./sb upgrade apply, the v2026.12.1 service logged: 'M 00:12:02   Reading the worker's running work ... failed (continuing): ERROR: column t.queue does not exist (SQLSTATE 42703)'. The upgrade continued, but the operator loses the account of which worker tasks were running when the upgrade stopped them.

## Principle
Find which query reads t.queue and which schema it expects; fix the query or its schema, do not hide the message.

## Details
Version: v2026.12.1 (612bd8ca) binary, schema as installed by v2026.12.1 on a fresh Ubuntu 26.04 guest. Command: ./sb upgrade apply <commit> (service executes). Log line in the row log at tmp/logs (copy in duckling's statbus_d/tmp/ua-shots/run2-*-log.txt).

## Depends on

## Acceptance
- [ ] An upgrade from the release that has the fix logs the worker's running work without an SQL error on a guest

## Notes


## History
- 2026-12-16T15:16 todo -> doing/active (take with 13jcq7)
