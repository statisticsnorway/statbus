---
id: 9crtkc
title: "PostgREST v16.6: exact counts, serves through a failed schema reload"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzu5"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-01T23:14"
done_release: "v2026.12.0"
---

## Goal
Every installation runs PostgREST v16.6, the current major line, with StatBus's API answering as on v14.18.

## Purpose
v14 gets only fixes; v16 counts exactly without a double count, keeps serving when a schema reload fails, and is where upstream fixes land first.

## Principle
One image bump, no config change unless a v16 breaking change requires one; StatBus's requests must not log v16's deprecation warning for aliased-embed filters.

## Details
v16 breaking changes checked against StatBus: jwt-role-claim-key JSON Path (we do not set it); PostgreSQL 13 dropped (we run 18); db-schemas may not hold pg_catalog or information_schema (we expose public); Prefer: timezone strict (app sends none). Deprecation: filters naming an aliased embed by its table name log a warning and send a Warning header. Files: docker-compose.rest.yml, docker/compose/upgrade-sandbox.yml.

## Depends on

## Acceptance
- [x] docker-compose.rest.yml and docker/compose/upgrade-sandbox.yml pin postgrest/postgrest:v16.6
- [x] The test slot runs v16.6 with ./dev.sh test fast green
- [x] The test slot runs v16.6 with every e2e spec green in Chromium, and the map specs green in Firefox
- [x] The rest container's log over the test runs holds no deprecation warning
- [x] [Owner] jhf approves the release it goes out with; recorded in a task note; outcome: released in that RC's stable, or held, which keeps v16.6 on master for the next release

## Questions
- 2026-12-01T21:21 question 1 by hibiscus to jhf:
  Do you approve the PostgREST v16.6 bump for release? It ships in rc.04, which ./sb release stable promotes once its ladder is green.
  answered 2026-12-01T22:08 by hibiscus:
    jhf 22:08 (in session): Approved; v16.6 goes out with rc.04's stable release.

## Notes


check 1: 41b5adc13 on review/9crtkc-postgrest-v16: docker-compose.rest.yml and upgrade-sandbox.yml pin postgrest/postgrest:v16.6.
check 3: rest at pgrst.log_level=warn (ALTER ROLE authenticator, reloaded, then reset) over the full Chromium e2e run (28/28): no WARNING lines (tmp/test-9crtkc-e2e-warn.log). Control: a deliberate GET /region?select=p:region(*)&region.id=eq.1 logged v16's 'Embedded resource was referenced by relation name' warning, so warn level was live. The app's one aliased embed (external_ident_type:type_id in inspect.tsx) filters on the root table.
jhf 2026-12-01 13:33: land v16 after the v14.18 RC (v2026.12.0-rc.01), then cut the next RC.
e2e on v16.6 at the test slot: Chromium 28/28 (tmp/test-9crtkc-e2e-chromium.log, and again 28/28 at log-level warn, tmp/test-9crtkc-e2e-warn.log); Firefox search-map + reports-map 19/19 (tmp/test-9crtkc-e2e-firefox.log).
check 2: FORCE=1 ./dev.sh test fast on the test slot with rest on v16.6: All 147 passed, EXIT 0 (tmp/test-9crtkc-fast.log). Branch CI app build & lint success; Fast Tests dispatched on the branch (run 46663655930).
Landed: master fast-forwarded to 41b5adc13 (jhf 13:33 'you land v16'). Branch Fast Tests dispatch 46663655930 was cancelled by the job's 30-minute timeout during 'Start services' (a workflow_dispatch on a branch builds images locally, 29 min), not a test failure; the local suite on v16.6 passed 147/147 and master's push runs Fast Tests on the published images.
landed 41b5adc on master 2026-12-01: deps(rest): PostgREST v16.6, the current major line (9crtkc)
RC v2026.12.0-rc.02 cut at 41b5adc13 (tmp/9crtkc-prerelease.log); fleet running.
rc.02 Test Hardening run 46670924535 failed in install-stack: the runner could not reach archive.ubuntu.com:80 during the db image's apt-get update (connection timed out), not PostgREST. Rerun of the failed job requested 15:08.
jhf approved 2026-12-01 22:08 in session: v16.6 goes out with v2026.12.0-rc.04's stable release. Check 5 ticks when he has run ./sb release stable for rc.04.
jhf 22:18 in session: rc.04 goes to the Norway canary first (he is upgrading Norway now), then he runs ./sb release stable for rc.04 once the upgrade arcs are green.
check 5: jhf approved 22:08; released 23:14 as v2026.12.0 (stable promotion of v2026.12.0-rc.04 at d7840914b; every gate green incl. Norway canary 21:54; tmp/rc04-stable.log).
shipped in v2026.12.0 (41b5adc)
## History
- 2026-12-01T13:37 todo -> doing/active (take with n89cmm)
- 2026-12-01T21:21 doing/active -> doing/asked (ask)
- 2026-12-01T22:08 answered asked, by hibiscus, for hibiscus (doing/asked -> doing/active):
  > Do you approve the PostgREST v16.6 bump for release? It ships in rc.04, which ./sb release stable promotes once its ladder is green.
  jhf 22:08 (in session): Approved; v16.6 goes out with rc.04's stable release.
- 2026-12-01T22:08 answer 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-01T22:08 answer 1 acknowledged by rabbit
- 2026-12-01T23:14 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-01T23:14 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-01T23:14 doing/review -> done (done); was doing_since: 2026-12-01T13:37; doing_with: n89cmm; review_by: rabbit; review_since: 2026-12-01T23:14
