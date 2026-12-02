---
id: f51dxt
title: "Search shows each identifier's code while choosing and typing it"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzs"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T19:31"
---

## Goal
On /search a person sees each identifier type's code beside its name while picking and typing, not only once applied.

## Purpose
Owner 2026-12-02: the applied filter badge already shows the code (e.g. tax_ident), but while searching you only see the name, so you cannot tell which identifier type you are filtering on or match it to an import column.

## Principle
Show the name with the code in small grey text after it, wherever an identifier is offered for filtering: the filter button, its popover input label and placeholder, and the table header's identifier names. The code is the type's code, as the import column and URL use it. Names stay first; nothing else changes.

## Details
app/src/app/search/filters/external-ident/external-ident-options.tsx (ConditionalFilter title = externalIdentType.name), external-ident-inputs.tsx (Label and placeholder use identType.name), hierarchical-ident-inputs.tsx, active-external-ident-badges.tsx (already shows code), components/statistical-unit-table-header.tsx line 45 (names joined by ' | ').

## Depends on

## Acceptance
- [x] On /search, the identifier filter button, its input label and the table header show each identifier type's name with its code (e.g. 'Organisasjonsnummer tax_ident'); a component test red before, green after
- [x] Checked in Chromium and Firefox on a slot with two identifier types

## Notes

Owner 2026-12-02 19:06 screenshot: the Identifiers button's applied badge reads 'tax_ident: asdfasdf', but the popover's input labels read 'Tax Identifier', 'Statistical Identifier' with no code. The labels in that popover are the main place to add the code.


Delegated 2026-12-02 19:12 to a worker in statbus_test (hibiscus's slot, https://test.statbus.org:3031, next dev :3037); app-only change.
landed d386094 on master 2026-12-02: app: search shows each identifier type's code after its name (f51dxt)
Worker: d3860948 + follow-up separator commit. IdentTypeName (ident-type-name.tsx) shows name + code in grey (text-xs text-gray-500) in Identifiers popover labels, hierarchical inputs, table header; placeholders 'Search by Name (code)'. Unit test src/app/search/__tests__/ident-type-code.test.tsx: red 4/4 failed before (tmp/f51dxt-red.log), green 4/4 after (tmp/f51dxt-green.log); search jest 140 passed. e2e tests/e2e/search-ident-codes.spec.ts on https://test.statbus.org:3031 (dev :3037 started by worker): Chromium passed, Firefox passed; screenshots tmp/f51dxt-chromium.png, tmp/f51dxt-firefox.png (Tax Identifier tax_ident, Person Identifier person_ident).
landed d5f4895 on master 2026-12-02: app: space the separator between identifier names in the search header (f51dxt)
check 1: d3860948a+d5f489580: IdentTypeName shows 'Tax Identifier tax_ident' in the popover label, placeholder, hierarchical inputs and table header; ident-type-code.test.tsx 4/4 red before, green after; app build & lint success on bc7009162
check 2: search-ident-codes.spec.ts green in Chromium and Firefox on test.statbus.org:3031; tmp/f51dxt-{chromium,firefox}.png show Tax Identifier tax_ident and Person Identifier person_ident
## History
- 2026-12-02T19:11 todo -> doing/active (take with pprqev)
- 2026-12-02T19:31 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-02T19:31 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T19:31 doing/review -> done (done); was doing_since: 2026-12-02T19:11; doing_with: pprqev; review_by: rabbit; review_since: 2026-12-02T19:31
