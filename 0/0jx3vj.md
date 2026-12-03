---
id: 0jx3vj
title: "Map's 'without a region' count asks /rest for quality_finding, which is gone"
state: "done"
type: feature
priority: ""
assignee: ["worker-0jx3vj"]
labels: []
group: ""
rank: "zzzzzzzzzztf"
created: 2026-11-29
updated: 2026-11-29
model: "claude-opus-4"
branch: "review/5necw2-region-kinds"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-11-29T02:15"
done_release: "v2026.12.0"
---

## Goal
The Regions map's 'Units in <country> without a region' row shows its number.

## Purpose
SearchMapPageClient counts with select=unit_id,quality_finding!inner() and quality_finding.rule=eq.missing_region; quality_finding was replaced by statistical_unit.quality_check_ids (h9mhxe), so PostgREST answers 400 and the row shows '…' forever.

## Principle
The count reads the same finding the missing_region check lists, as the List does.

## Details
Seen on slot c 2026-11-29 while checking 5necw2: HEAD /rest/statistical_unit?domestic=is.true&...&select=unit_id,quality_finding!inner()&quality_finding.rule=eq.missing_region... -> 400 (tmp/5necw2-map-diag.spec.ts). The facets hold 1 establishment without a region at the time. resolveQualityForCount in SearchMapPageClient.tsx.

## Depends on

## Acceptance
- [x] The map at the country shows the missing_region count (a Playwright check reads the number)

## Notes


landed 7cd70d6 on master 2026-11-29: app: map counts read a quality check by its id and kind, not quality_finding…


Fixed in 7cd70d641 (master, CI all green: Fast Tests, app build & lint, Go Test, Images, Harness). Counts use qualityCheckFilter (shared with the list, quality-search.ts) and readQualityCheck (shared with resolveSearchResource). Jest red tmp/test-0jx3vj-red.log, green tmp/test-0jx3vj-green.log, full suite 639 pass tmp/test-0jx3vj-all.log.
check 1: Playwright tmp/0jx3vj-map.spec.ts on slot c: row reads 'without a region 1', HEAD ...quality_check_ids=cs.{1}&select=unit_id&limit=0 -> 206 */1 (tmp/test-0jx3vj-live.log, tmp/0jx3vj-map.png)
Reflection (open, 2026-11-29, goat): The worker brief said 'HEAD answers 200', but PostgREST answers 206 for limit=0 with count=exact. Otherwise nothing misled me.
shipped in v2026.12.0 (7cd70d6)
## History
- 2026-11-29T01:53 todo -> doing/active (take)
- 2026-11-29T02:15 doing/active -> done (done); was doing_since: 2026-11-29T01:53
