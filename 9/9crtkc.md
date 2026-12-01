---
id: 9crtkc
title: "PostgREST v16.6: faster counts, serves through a failed schema reload"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-01
updated: 2026-12-01
doing_since: "2026-12-01T13:37"
doing_with: "n89cmm"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
---

## Goal
Every installation runs PostgREST v16.6, the current major line, with StatBus's API answering as on v14.18.

## Purpose
v14 gets only fixes; v16 counts exactly without a double count, keeps serving when a schema reload fails, and is where fixes land first. Owner 2026-12-01 13:33: land v16 after the v14.18 RC.

## Principle
One image bump, no config change unless a v16 breaking change requires one; StatBus's requests must not log v16's deprecation warning for aliased-embed filters.

## Details
v16 breaking changes checked against StatBus: jwt-role-claim-key JSON Path (we do not set it); PostgreSQL 13 dropped (we run 18); db-schemas may not hold pg_catalog or information_schema (we expose public); Prefer: timezone strict (app sends none). Deprecation: filters naming an aliased embed by its table name log a warning and send a Warning header. Files: docker-compose.rest.yml, docker/compose/upgrade-sandbox.yml.

## Depends on

## Acceptance
- [x] docker-compose.rest.yml and docker/compose/upgrade-sandbox.yml pin postgrest/postgrest:v16.6
- [ ] The test slot runs v16.6 with ./dev.sh test fast and the e2e specs green, in Chromium and Firefox for the map specs
- [ ] The rest container's log over the test runs holds no deprecation warning
- [ ] [Owner] jhf approves the release it goes out with; recorded in a task note

## Notes


check 1: 41b5adc13 on review/9crtkc-postgrest-v16: docker-compose.rest.yml and upgrade-sandbox.yml pin postgrest/postgrest:v16.6.
## History
- 2026-12-01T13:37 todo -> doing/active (take with n89cmm)
