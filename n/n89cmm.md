---
id: n89cmm
title: "PostgREST v14.18: no stuck clock, so a fresh login is not refused"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzw"
created: 2026-11-30
updated: 2026-11-30
doing_since: "2026-12-01T12:53"
stage: "active"
model: "claude-opus-5-5"
branch: "review/n89cmm-postgrest-v14-18"
worktree: "/Users/jhf/ssb/statbus_test"
---

## Goal
Every installation runs PostgREST v14.18, whose JWT check reads the system clock, so a fresh token is never refused as issued in the future.

## Purpose
2026-11-30 mz.statbus.org: after login every /rest call answered 401 PGRST303 'JWT issued at future' (22 times since 10:24) while all clocks agreed; restarting only statbus-mz-rest cleared it at 18:39. PostgREST before v14.17 caches its clock (auto-update) and the cache can freeze; v14.17 (#5159) fixed the frozen cache and v14.18 (#5196) removed it. All ten niue slots run v14.14.

## Principle
The smallest step that removes the bug: v14.14 to v14.18 within the v14 line, not a jump to v16 (latest 16.6), which is its own upgrade with its own review. Delivered through a release, never by hand on the servers.

## Details
docker-compose.rest.yml image postgrest/postgrest:v14.14. Evidence: tmp/journal.md 18:32; restart 18:39 (same token 401 then 200 on region, user, stat_definition_enabled). Release notes v14.15 to v14.18 to read for breaking changes before the bump.

## Depends on

## Acceptance
- [x] docker-compose.rest.yml pins postgrest/postgrest:v14.18, and the test slot runs it with the SQL suite (./dev.sh test fast) and the e2e specs green
- [x] The release notes of v14.15, v14.16, v14.17 and v14.18 are read and anything affecting StatBus is noted here
- [ ] [Owner] jhf approves the bump and the release it goes out with; recorded in a task note; outcome: released, or held as he says

## Notes

check 2: Changelog v14 (raw CHANGELOG.md, v14 branch): 14.15 fix admin server dying silently (#5012); 14.16 fix admin server crashing without recovery (#5096); 14.17 JWT validation uses wrong current time (auto-update, #5159); 14.18 fix sporadic PGRST303 'JWT issued at future' (#5196, no clock cache) and wrong log time after idle (#5213). All fixes, no config or API change; nothing in StatBus to adapt (we set PGRST_JWT_SECRET, PGRST_JWT_AUD, admin port loopback-only).


check 1: 7f5a784a6 pins v14.18 (also upgrade-sandbox). Test slot rest recreated on postgrest/postgrest:v14.18 12:54, schema cache loaded, /rest 200, login OK. ./dev.sh test fast: All 147 passed, EXIT 0 (tmp/test-n89cmm-fast.log). e2e Chromium 28 specs: 26 passed + 2 failures diagnosed, neither PostgREST: import-job-creator hit PGRST204 'empty_cells' because the test slot DB was 9 migrations behind master (sb migrate up fixed it); search-map 0-key read the view before the map settled (fixed to poll). Rerun 12/12 Chromium, 0-key 3/3 repeated, Firefox search-map+reports-map 19/19. Branch CI app build & lint success.
Check 1 holds two things, both shown in its evidence: (a) the v14.18 pin in docker-compose.rest.yml and upgrade-sandbox.yml at 7f5a784a6; (b) ./dev.sh test fast 147/147 and the e2e specs green on the test slot running v14.18. It was ticked before the review asked for the split, so it is kept as one rather than rewritten.
## History
- 2026-12-01T12:53 todo -> doing/active (take)
