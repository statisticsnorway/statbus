---
id: xhwh8r
title: "Each tab keeps its own time frame; a new tab opens on the live frame"
state: "doing"
type: feature
priority: ""
assignee: ["otter"]
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-11-29
updated: 2026-11-29
doing_since: "2026-11-29T09:16"
stage: "review"
model: "claude-opus-4-5"
branch: "fix/0jx3vj"
worktree: "/Users/jhf/ssb/statbus_c"
review_by: "rabbit"
review_since: "2026-11-29T09:26"
---

## Goal
Each browser tab shows its own time frame, chosen in that tab, and a new tab opens on the live frame.

## Purpose
Owner 2026-11-29 08:05-08:16: one stored frame shared by every tab made tabs overwrite each other (a tab opened 27 Nov kept writing yesterday's live frame; every open Search refetched ~25 times a second), and it prevents comparing two years in two tabs.

## Principle
A tab stores only the frame's ident, in its own sessionStorage; the frame's period and valid_on always come from the tab's own list of frames (public.time_frame). Nothing about the frame is shared between tabs, so no tab can overwrite another. No reconciling between tabs.

## Details
Today: selectedTimeFrameAtom = atomWithStorage('selectedTimeFrame') in localStorage holds the whole row (app/src/atoms/app.ts); timeFrameAutoSelectEffectAtom + reconcileSelectedTimeFrame (app/src/atoms/app-derived.ts, app/src/lib/time-frame.ts) were the 2026-11-27 workaround for the midnight fight. Users: search.ts (validOn), import.ts, reset-confirmation-dialog.tsx, DebugInspector.tsx, JotaiAppProvider.tsx. Reload keeps the tab's frame (sessionStorage); ask the owner if reload should return to live. Observed 2026-11-29 08:05 in the owner's Firefox: tab 144 (loaded 2026-11-27 19:35, old code) wrote valid_on 2026-11-28 68 times in 2 s while tabs 145/160/161 wrote 2026-11-29.

## Depends on

## Acceptance
- [x] A jest test: two tabs (two stores with separate session storage) select different frames and each keeps its own; nothing written by one is read by the other
- [x] A new tab with nothing stored opens on the live frame; a test asserts it
- [x] A tab whose list of frames changes (the day moves) shows the live frame's new valid_on without writing anything another tab reads; reconcileSelectedTimeFrame and its back-off are removed
- [x] Headless Firefox with two tabs on /search, one on live and one on another frame, shows each its own units and no repeated /rest/statistical_unit requests over 10 s

## Notes


Branch review/xhwh8r-tab-time-frame @ ba4272ddd (CI app build & lint: success). Ident in sessionStorage 'timeFrameIdent' (lib/time-frame-selection.ts, atoms defined in base-data.ts beside timeFramesAtom to avoid an inspector TDZ cycle via app.ts). Red: tmp/test-xhwh8r-red.log (module missing); green: tmp/test-xhwh8r-green.log 6/6; full jest 639/639 tmp/test-xhwh8r-full.log; lint 0 errors; tsc ok. Firefox tmp/xhwh8r-two-tabs.json: A live 2026-11-29 rows shown, B prev 2025-12-31 (0 rows: slot c data all starts 2026-01-01), 0 list requests over 10 s in each, B keeps prev after reload, new tab C opens on live with ident null. Midnight: base data is not refetched on a timer or focus; a tab's live valid_on stays as loaded until base data is fetched again (reload/login/reset). Not added.
check 1: time-frame-selection.test.ts two stores+two storages, green log
check 2: test 'opens a new tab with nothing stored on the live frame'; Firefox tab C live
check 3: test 'follows the tab's list when valid_on moves, without writing'; reconcileSelectedTimeFrame removed
check 4: tmp/xhwh8r-two-tabs.json: 0 requests/10s each, A live, B prev
## History
- 2026-11-29T09:16 todo -> doing/active (take)
- 2026-11-29T09:26 doing/active -> doing/review (review: otter ticked the last own check)
- 2026-11-29T09:26 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-29T09:26 review 1 acknowledged by rabbit
