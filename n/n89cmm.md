---
id: n89cmm
title: "PostgREST v14.18: no stuck clock, so a fresh login is not refused"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzw8"
created: 2026-11-30
updated: 2026-11-30
model: "claude-opus-5-5"
branch: "review/n89cmm-postgrest-v14-18"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-01T22:03"
done_release: "v2026.12.0"
---

## Goal
Every installation runs PostgREST v14.18, whose JWT check reads the clock fresh each request, so no fresh token is refused as future.

## Purpose
2026-11-30 mz.statbus.org: after login every /rest call answered 401 PGRST303 'JWT issued at future' (22 times since 10:24) while all clocks agreed; restarting only statbus-mz-rest cleared it at 18:39. PostgREST before v14.17 caches its clock (auto-update) and the cache can freeze; v14.17 (#5159) fixed the frozen cache and v14.18 (#5196) removed it. All ten niue slots run v14.14.

## Principle
The smallest step that removes the bug: v14.14 to v14.18 within the v14 line, not a jump to v16 (latest 16.6), which is its own upgrade with its own review. Delivered through a release, never by hand on the servers.

## Details
docker-compose.rest.yml image postgrest/postgrest:v14.14. Evidence: tmp/journal.md 18:32; restart 18:39 (same token 401 then 200 on region, user, stat_definition_enabled).

## Depends on

## Acceptance
- [x] docker-compose.rest.yml and docker/compose/upgrade-sandbox.yml pin postgrest/postgrest:v14.18
- [x] The test slot runs v14.18 with ./dev.sh test fast and the e2e specs (pnpm exec playwright test, E2E_BASE_URL=https://test.statbus.org:3031) green
- [x] Release notes v14.15 to v14.18 are read, their findings are in Notes, and StatBus needs no change for them
- [x] [Owner] jhf approves the bump and the release it goes out with; recorded in a task note; outcome: released, or held with his reason in a task note

## Questions
- 2026-12-01T21:21 question 1 by hibiscus to jhf:
  Do you approve the PostgREST v14.18 bump for release? It ships in rc.04 (v16.6 since rc.02 supersedes it on the wire); ./sb release stable promotes rc.04 once its ladder is green.
  answered 2026-12-01T22:03 by hibiscus:
    jhf 22:03 (in session): Yes, it's done; v16.6 (9crtkc) landed before v14.18 was released.

## Notes

check 2: Changelog v14 (raw CHANGELOG.md, v14 branch): 14.15 fix admin server dying silently (#5012); 14.16 fix admin server crashing without recovery (#5096); 14.17 JWT validation uses wrong current time (auto-update, #5159); 14.18 fix sporadic PGRST303 'JWT issued at future' (#5196, no clock cache) and wrong log time after idle (#5213). All fixes, no config or API change; nothing in StatBus to adapt (we set PGRST_JWT_SECRET, PGRST_JWT_AUD, admin port loopback-only).


check 1: 7f5a784a6 pins v14.18 (also upgrade-sandbox). Test slot rest recreated on postgrest/postgrest:v14.18 12:54, schema cache loaded, /rest 200, login OK. ./dev.sh test fast: All 147 passed, EXIT 0 (tmp/test-n89cmm-fast.log). e2e Chromium 28 specs: 26 passed + 2 failures diagnosed, neither PostgREST: import-job-creator hit PGRST204 'empty_cells' because the test slot DB was 9 migrations behind master (sb migrate up fixed it); search-map 0-key read the view before the map settled (fixed to poll). Rerun 12/12 Chromium, 0-key 3/3 repeated, Firefox search-map+reports-map 19/19. Branch CI app build & lint success.
Old check 1 split by the task review into checks 1 (pin) and 2 (test slot run); the check-1 note above is the evidence for both. Old check 2 is now check 3.
jhf 2026-12-01 13:33: 'Land v14.18 i.e. cut an RC'. Landed: master fast-forwarded to 7f5a784a6, branch deleted. RC next.
landed 7f5a784 on master 2026-12-01: deps(rest): PostgREST v14.18, whose JWT clock no longer freezes (n89cmm)
RC v2026.12.0-rc.01 cut at 7f5a784a6 (all prerelease gates green, tmp/n89cmm/prerelease.log); fleet orchestrator running on GitHub.
check 4: jhf approved 2026-12-01 22:03 in session: done; v16.6 (9crtkc, landed 41b5adc13, rc.02) superseded it before a stable release, so v14.18 ships only as the step to v16.6.
shipped in v2026.12.0 (7f5a784)
## History
- 2026-12-01T12:53 todo -> doing/active (take)
- 2026-12-01T21:21 doing/active -> doing/asked (ask)
- 2026-12-01T22:03 answered asked, by hibiscus, for hibiscus (doing/asked -> doing/active):
  > Do you approve the PostgREST v14.18 bump for release? It ships in rc.04 (v16.6 since rc.02 supersedes it on the wire); ./sb release stable promotes rc.04 once its ladder is green.
  jhf 22:03 (in session): Yes, it's done; v16.6 (9crtkc) landed before v14.18 was released.
- 2026-12-01T22:03 answer 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-01T22:03 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-01T22:03 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-01T22:03 doing/review -> done (done); was doing_since: 2026-12-01T12:53; review_by: rabbit; review_since: 2026-12-01T22:03
- 2026-12-01T22:04 answer 1 acknowledged by rabbit
- 2026-12-01T22:04 review 1 acknowledged by rabbit
