---
id: 5vcdrr
title: "./sb upgrade register \u003ctag\u003e fetches a tag the box has not fetched yet"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-02
updated: 2026-12-02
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
- [ ] The LXD fleet of the RC that carries 21a25ef3e passes 0-https-only-egress

## Notes

check 1: 21a25ef3e: TestRegisterTargetLocal_FetchesUnfetchedReleaseTag red without the tag case (tmp/regfetch-red.log), green with it; Go Test CI green on 21a25ef3e
