---
id: 5vcdrr
title: "./sb upgrade register \u003ctag\u003e fetches a tag the box has not fetched yet"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzz3"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-03T04:35"
---

## Goal
Registering a release tag right after it is cut works on a box whose checkout predates the tag.

## Purpose
v2026.12.2-rc.01's LXD fleet failed 0-https-only-egress: register refused the new tag until the box's own discovery fetched it 30 s later.

## Principle
register makes its target local before resolving it, for a release tag as for a full commit SHA; a present ref costs no fetch.

## Details
Fixed in 21a25ef3e (ensureRegisterTargetLocal in cli/internal/upgrade/service.go). Go test TestRegisterTargetLocal_FetchesUnfetchedReleaseTag: red without the tag case (tmp/regfetch-red.log), green with it; go test ./internal/upgrade passes; Go Test CI green on 21a25ef3e. Evidence of the defect: run 46877894590, scenario 0-https-only-egress log.

## Depends on

## Acceptance
- [x] Go test TestRegisterTargetLocal_FetchesUnfetchedReleaseTag fails without the fix and passes with it
- [x] The LXD fleet of the RC that carries 21a25ef3e passes 0-https-only-egress

## Notes

check 1: 21a25ef3e: TestRegisterTargetLocal_FetchesUnfetchedReleaseTag red without the tag case (tmp/regfetch-red.log), green with it; Go Test CI green on 21a25ef3e


check 1: 21a25ef3e: TestRegisterTargetLocal_FetchesUnfetchedReleaseTag red without the tag case (tmp/regfetch-red.log), green with it; Go Test CI green on 21a25ef3e
Seen by hare 2026-12-02 on the manual box: ./sb upgrade register refuses a 9-character commit id (cd47eedcc); it accepts only the full id or exactly 8 characters. A unique prefix of any length from 7 up, like git, is what an operator copies from the page or git log.
check 2: rc.04 (v2026.12.2-rc.04 at d10e913d6, carries 21a25ef3e) LXD fleet 47029526158: 0-https-only-egress PASS; fleet 29/29 PASS. Artifact statbus_test/tmp/rc04-fleet/0-https-only-egress.log
## History
- 2026-12-02T17:29 todo -> doing/active (take)
- 2026-12-02T17:29 doing/active -> doing/waiting (wait)
- 2026-12-03T04:35 doing/waiting -> done (done); was doing_since: 2026-12-02T17:29; waiting_asked_by: hibiscus; waiting_on: v2026.12.2-rc.02's LXD fleet: 0-https-only-egress passes (check 2); waiting_since: 2026-12-02T17:29
