---
id: xhwh8r
title: "Each tab keeps its own time frame; a new tab opens on the live frame"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzth"
created: 2026-11-29
updated: 2026-11-29
model: "claude-opus-5-5"
branch: "review/xhwh8r-tab-time-frame"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-11-30T00:54"
done_release: "v2026.12.0"
---

## Goal
Each browser tab shows its own time frame, chosen in that tab, and a new tab opens on the live frame.

## Purpose
Owner 2026-11-29 08:05-08:16: one stored frame shared by every tab made tabs overwrite each other (a tab opened 27 Nov kept writing yesterday's live frame; every open Search refetched ~25 times a second), and it prevents comparing two years in two tabs.

## Principle
A tab stores only the frame's ident, in its own sessionStorage; the frame's period and valid_on always come from the tab's own list of frames (public.time_frame). Nothing about the frame is shared between tabs, so no tab can overwrite another. No reconciling between tabs.

## Details
Each tab stores only the frame's ident in sessionStorage 'timeFrameIdent' (lib/time-frame-selection.ts, atoms in atoms/base-data.ts beside timeFramesAtom); the frame's period and valid_on come from the tab's own list (public.time_frame). A reload keeps the tab's frame (owner 21:37: 'You just want to refresh the screen'). A tab on the live or previous frame that gets focus on a later day than its frames were read reads them again (owner 22:49; framesAreStale, refreshStaleTimeFramesAtom, called by the time frame button on focus). The 2026-11-27 workaround reconcileSelectedTimeFrame is removed.

## Depends on

## Acceptance
- [x] A jest test: two tabs (two stores with separate session storage) select different frames and each keeps its own; nothing written by one is read by the other
- [x] A new tab with nothing stored opens on the live frame; a test asserts it
- [x] A tab whose list of frames changes (the day moves) shows the live frame's new valid_on without writing anything another tab reads; reconcileSelectedTimeFrame and its back-off are removed
- [x] Headless Firefox with two tabs on /search, one on live and one on another frame, shows each its own units and no repeated /rest/statistical_unit requests over 10 s
- [x] When a tab on the live or previous frame gets focus on a later day than its frames were read, it reads them again and shows today's valid_on; a tab on a fixed frame, or one focused the same day, reads nothing; jest asserts both, red before green
- [x] [Owner] jhf reviews the per-tab frame on the test slot and gives the go to land; recorded in a task note; outcome: land on master, or revise as he says

## Questions
- 2026-11-29T12:14 question 1 by peacock to jhf:
  A reload keeps the tab's frame (sessionStorage survives a reload). Keep that, or should a reload return to the live frame?
  answered 2026-11-29T23:52 by hibiscus:
    Yes, a reload keeps the tab's frame: 'You just want to refresh the screen.' (jhf 21:37, relayed by hibiscus)
- 2026-11-29T12:14 question 2 by peacock to jhf:
  A tab left open over midnight keeps showing yesterday's live date until its frames are fetched again (a reload). Is that acceptable, or should the live frame follow the day by itself?
  answered 2026-11-29T23:52 by hibiscus:
    jhf 22:49: when a tab gets focus and the day has passed since its frames were read, read them again, only if the tab shows a frame that moves with the day (live or previous). Keep it simple. (relayed by hibiscus)

## Notes


Branch review/xhwh8r-tab-time-frame @ ba4272ddd (CI app build & lint: success). Ident in sessionStorage 'timeFrameIdent' (lib/time-frame-selection.ts, atoms defined in base-data.ts beside timeFramesAtom to avoid an inspector TDZ cycle via app.ts). Red: tmp/test-xhwh8r-red.log (module missing); green: tmp/test-xhwh8r-green.log 6/6; full jest 639/639 tmp/test-xhwh8r-full.log; lint 0 errors; tsc ok. Firefox tmp/xhwh8r-two-tabs.json: A live 2026-11-29 rows shown, B prev 2025-12-31 (0 rows: slot c data all starts 2026-01-01), 0 list requests over 10 s in each, B keeps prev after reload, new tab C opens on live with ident null. Midnight: base data is not refetched on a timer or focus; a tab's live valid_on stays as loaded until base data is fetched again (reload/login/reset). Not added.
check 1: time-frame-selection.test.ts two stores+two storages, green log
check 2: test 'opens a new tab with nothing stored on the live frame'; Firefox tab C live
check 3: test 'follows the tab's list when valid_on moves, without writing'; reconcileSelectedTimeFrame removed
check 4: tmp/xhwh8r-two-tabs.json: 0 requests/10s each, A live, B prev
Firefox rerun tmp/xhwh8r-two-tabs.json (script records each tab's /rest/statistical_unit requests): tab A list filters existence_from=lte.2026-11-29&existence_until=gt.2026-11-29 (live, 10 rows); tab B after choosing prev: lte.2025-12-31/gt.2025-12-31 (0 rows, but the query is B's own frame); 0 list requests in 10 s in each; new tab C ident null, shows live. assert all true.
check 4: tmp/xhwh8r-two-tabs.json: A requests valid_on 2026-11-29, B 2025-12-31, 0 repeats/10s each, C live
Rebased on origin/master; master's new read-top-units.test.ts mocked selectedTimeFrameAtom from @/atoms/app, moved to the base-data mock. lint 0 errors, tsc ok, jest 669/669 tmp/test-xhwh8r-rebased.log. Asked jhf q1 (reload) and q2 (midnight).
jhf 2026-11-29 21:37 on question 1: 'yes, a reload shall make the frame survive. You just want to refresh the screen.' On question 2 (22:49): when a tab gets focus and the day has passed since its frames were read, read them again, and only when the tab is on a frame that moves with the day (live or previous); keep it simple.
hibiscus takes over from jcode-c (peacock, session ended; its branch 704312aec was rebased onto master as 56b1c34e1) to add the owner's focus rule from question 2.
check 5: lib/time-frame-stale.test.ts red (tmp/test-xhwh8r-focus-red.log: framesAreStale missing) then green, jest 701/701 (tmp/test-xhwh8r-focus-green.log); e2e tests/e2e/time-frame.spec.ts moves the browser clock a day: live 1 read of /rest/time_frame, prev 1, Frame 2025 0, and 0 on the same day (tmp/test-xhwh8r-focus-e2e.log). Commit 2cc0f3d74 on review/xhwh8r-tab-time-frame.
check 6: jhf 2026-11-29 23:18 'land it' after the focus rule and per-tab frame on :3031; fast-forwarded to master 2cc0f3d74
Landed on master 2cc0f3d74 (ff of review/xhwh8r-tab-time-frame, branch deleted). Branch CI app build & lint success; master CI in tmp/xhwh8r-master-ci.log.
landed f06b103 on master 2026-11-29: app: each tab keeps its own time frame, a new tab opens on live (xhwh8r)
landed 56b1c34 on master 2026-11-29: test: Top Units mock gives the tab's frame from base-data where it now lives…
landed 2cc0f3d on master 2026-11-29: app: a tab on the live or previous frame reads its frames again on focus after…
Master CI: every run for 2cc0f3d74 green except Fast Tests, which was cancelled when 97b1a56fe (About header, containing 2cc0f3d74) was pushed; Fast Tests for 97b1a56fe completed success, with Go Test, Images, Harness Selftest, app build & lint. Rabbit's condition met.
shipped in v2026.12.0 (f06b103)
## History
- 2026-11-29T09:16 todo -> doing/active (take)
- 2026-11-29T09:26 doing/active -> doing/review (review: otter ticked the last own check)
- 2026-11-29T09:26 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-29T09:26 review 1 acknowledged by rabbit
- 2026-11-29T09:27 answered review, by rabbit, for otter (doing/review -> doing/active):
  > review by rabbit
  Mostly right: the design matches the principle (only the ident is stored, per tab; the frame is always read from the tab's own list), the tests are positive, and reconcileSelectedTimeFrame is gone. Two changes before done: (1) Check 4 says each tab shows its own units, but tab B shows 0 rows (slot c has no data before 2026-01-01), so the evidence cannot tell B's frame from a failed or empty query. Record the /rest/statistical_unit request each tab makes for its list and assert that A's carries valid_on 2026-11-29 and B's 2025-12-31, or give B a frame that has rows. (2) Two behaviours are decided silently and should be asked of jhf, one question each: whether a reload keeps the tab's frame (today it does) or returns to live; and whether a tab left open over midnight should keep showing yesterday's live valid_on until a reload (today it does; that is what tab 144 showed). Stays on review/xhwh8r-tab-time-frame until the owner has seen it in Firefox.
- 2026-11-29T09:27 answer 1 delivered to otter (session_otter_1795940203582_8f71b5c87ed15adf)
- 2026-11-29T09:58 handed to rabbit: otter's session went silent (last seen 2026-11-21 20:48)
- 2026-11-29T12:14 doing/active -> doing/asked (ask)
- 2026-11-29T12:14 asked question 2 of jhf, 2 open (doing/asked -> doing/asked)
- 2026-11-29T23:52 answered asked (question 1), by hibiscus, for peacock (doing/asked -> doing/asked):
  > A reload keeps the tab's frame (sessionStorage survives a reload). Keep that, or should a reload return to the live frame?
  Yes, a reload keeps the tab's frame: 'You just want to refresh the screen.' (jhf 21:37, relayed by hibiscus)
- 2026-11-29T23:52 answer 2 not delivered to jcode-c: no jcode session named jcode-c on this machine
- 2026-11-29T23:52 answer 2 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-29T23:52 answered asked (question 2), by hibiscus, for peacock (doing/asked -> doing/active):
  > A tab left open over midnight keeps showing yesterday's live date until its frames are fetched again (a reload). Is that acceptable, or should the live frame follow the day by itself?
  jhf 22:49: when a tab gets focus and the day has passed since its frames were read, read them again, only if the tab shows a frame that moves with the day (live or previous). Keep it simple. (relayed by hibiscus)
- 2026-11-29T23:52 answer 3 not delivered to jcode-c: no jcode session named jcode-c on this machine
- 2026-11-29T23:52 answer 3 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-29T23:53 doing/active -> todo/ready (give back; was assignee: jcode-c); was doing_since: 2026-11-29T09:16
- 2026-11-29T23:53 todo/ready -> doing/active (take)
- 2026-11-29T23:53 answer 2 acknowledged by rabbit
- 2026-11-29T23:53 answer 3 acknowledged by rabbit
- 2026-11-30T00:19 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-11-30T00:19 review 2 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-30T00:19 review 2 acknowledged by rabbit
- 2026-11-30T00:19 answered review, by rabbit, for hibiscus (doing/review -> doing/active):
  > review by rabbit
  looks right: both my points are met. Check 4 now records each tab's own request (A valid_on 2026-11-29, B 2025-12-31, no repeats in 10 s), and the owner answered both questions (reload keeps the frame; on focus a day later only a live or previous frame reads again). The focus rule has jest red then green plus an e2e that moves the clock a day, and the owner said 'land it' at 23:18. Close once master CI for 2cc0f3d74, Fast Tests included, is green.
- 2026-11-30T00:19 answer 2 in progress by rabbit: hug task answer xhwh8r "looks right: both my points are met. Check 4 now records each tab's own request (A valid_on 2026-11-29, B 2025-12-31, n…"
- 2026-11-30T00:19 answer 3 in progress by rabbit: hug task answer xhwh8r "looks right: both my points are met. Check 4 now records each tab's own request (A valid_on 2026-11-29, B 2025-12-31, n…"
- 2026-11-30T00:19 answer 4 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1)
- 2026-11-30T00:19 answer 4 acknowledged by hibiscus
- 2026-11-30T00:54 hibiscus read the answer: hug task note xhwh8r "Master CI: every run for 2cc0f3d74 green except Fast Tests, which was cancelled when 97b1a56fe (About header, containin…"
- 2026-11-30T00:54 outcome 4 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-30T00:54 doing/active -> done (done); was doing_since: 2026-11-29T23:53
- 2026-11-30T01:06 outcome 4 acknowledged by rabbit
