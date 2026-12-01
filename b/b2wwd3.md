---
id: b2wwd3
title: "Search map gets more height on an ordinary laptop screen"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzyl"
created: 2026-11-30
updated: 2026-11-30
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-01T13:11"
done_release: "v2026.12.0"
---

## Goal
On /search/map the map and its side panel are tall enough on a 1366x768 or 1440x900 screen to read the panel below the unit-type box.

## Purpose
Hedda 2026-11-29 19:36 (Slack DM, owner's to-do): on an ordinary screen she cannot see what is under the box with the unit choice on the right; it works when she zooms out. A taller box also gives a taller map.

## Principle
The map and its side panel fill the window's height below the top bar; the header and filters above scroll away, so the map is never squeezed by them. No other layout changes.

## Details
Before: main was calc(100vh - 56px) with the title and two rows of filters inside it, so the map and panel got 476 px at 1366x768, 608 at 1440x900 and 832 at 1920x1080 (tmp/test-b2wwd3-red.log; the panel holds about 5,000 px). After: the map row is the window's height less the measured top bar (useHeightBelowTopBar, data-top-bar), 716 / 848 / 1032 px, and the title and filters scroll away above it. Code: app/src/app/search/map/regions-map.tsx.

## Depends on

## Acceptance
- [x] At 1366x768 the map row is the window's height less the top bar (712 px), measured by a Playwright test, at 1440x900 and 1920x1080 likewise
- [x] [Owner] jhf reviews the map on the test slot and gives the go to land; recorded in a task note; outcome: land on master, or revise as he says
- [x] Over a map in a scrolling page a plain wheel scrolls the page and ⌘/Ctrl + wheel zooms the map; the expanded full-screen unit map zooms with a plain wheel; e2e asserts both

## Notes


check 1: e2e app/tests/e2e/search-map.spec.ts red before (476/608/832 vs 716/848/1032, tmp/test-b2wwd3-red.log), green on 8e86ab3a0 at 1366x768, 1440x900, 1920x1080 (tmp/test-b2wwd3-green.log); screenshots tmp/hedda-map/after-1366x768-*.png
On review/b2wwd3-search-map-height 8e86ab3a0, served by :3031 for the owner's review.
check 2: jhf 2026-11-30 00:04 'yes' after reproducing at laptop size in Firefox and seeing the fix on :3031; branch CI app build & lint success; fast-forwarded 8e86ab3a0 to master
landed 8e86ab3 on master 2026-11-30: app: the Search map and its panel take the window's height below the top bar…
00:11 rabbit (coordinator): 8e86ab3a0 is on origin/master already, ahead of check 2 (owner's go to land). Standing rule: nothing user-facing on master until the owner has seen it in Firefox. Not reverting at night: the change is small, tested, and only gives the map more height; the owner's look on check 2 decides keep or revise.
00:12 rabbit: correction to my 00:11 note: check 2 is ticked with jhf's 00:04 yes, so 8e86ab3a0 landed with the owner's go; nothing to decide. Reviewed the diff (regions-map.tsx, navbar data-top-bar, use-height-below-top-bar.ts, e2e): looks right.
00:12 rabbit: for hibiscus, the task's owner: check 1 says 712 px, but details and the green log say 716 at 1366x768; please make check 1 say 716. My wheel-over-map point in the review answer needs no reply, since jhf's 00:04 yes covers it. My 00:11 note is withdrawn by the 00:12 correction.
Wheel fix (owner 01:22 option A, MapLibre cooperative gestures) on review/b2wwd3-scroll-zoom 0857c29ac, served by :3031: e2e red (tmp/test-b2wwd3-wheel-red.log) then green 5/5 (tmp/test-b2wwd3-wheel-green.log); hint text 'Use Ctrl + scroll to zoom the map' (⌘ on a Mac), screenshot tmp/hedda-map/hint-desktop.png.
check 3: e2e app/tests/e2e/search-map.spec.ts: plain wheel over the map scrolls the page and Ctrl+wheel zooms (red: scrollY 0, tmp/test-b2wwd3-wheel-red.log); the expanded unit map zooms with a plain wheel; + zooms about the picked region (red: 56 px drift, tmp/test-b2wwd3-zoomabout-red.log; green within 2 px); 6/6 tmp/test-b2wwd3-zoomabout-green.log on db28bb54c
05:41 jhf: another agent stopped all Docker to save CPU; restarted; run only what an agent uses now. hibiscus stopped slots a, b, c (./sb stop all in each) and their idle dev servers (b :3057, c :3067); running: test (this work) and local (jhf's :3011/:3017).
05:52 rabbit, correcting my review answer: rebase review/b2wwd3-scroll-zoom onto origin/master before landing (not merge master in), so its five commits sit on top of master and nothing of master's (dbmsxy 4785013e3, afs5jm c76823a39/c4e2e4b28, dc5693 916c8e02f, z06znz 9c8116746) is reverted.
Acted on rabbit's answer 2: rebased review/b2wwd3-scroll-zoom onto master c4e2e4b28 (afs5jm), diff vs master is only the 7 map files. Found and fixed a race (Expand before MapLibre loads kept shared gestures): e2e red then green; whole search-map spec 7/7 twice. Branch head 461cbaf24.
jhf 18:17: 'pan to the eye', take it all the way. Landed on master d83eeb8ac (ff of review/b2wwd3-scroll-zoom rebased on 7759d1fc6; branch deleted): cooperative gestures, '⌘ + scroll / Pinch / Select, then + or −' hint, + and − pan the selection to the middle of the map in view, an empty-map click keeps the selection, Norway (path '') pickable, expand-while-loading fix. Branch CI app build & lint success; master CI in tmp/b2wwd3-master-ci2.log.
landed 2c3881e on master 2026-11-30: app: a map in a scrolling page shares the wheel with the page (b2wwd3)
landed 9836ee5 on master 2026-11-30: app: the map's scroll hint names both ways to zoom (b2wwd3)
landed d9ddf6f on master 2026-11-30: app: the map's scroll hint says only that the key with the wheel zooms where the…
landed 0373a06 on master 2026-11-30: app: the map's scroll hint reads '⌘ + scroll to zoom' (b2wwd3)
landed 6b551c1 on master 2026-11-30: app: the map's + and − zoom about the selected region or unit, and the hint…
landed d59582d on master 2026-11-30: app: a unit map expanded while MapLibre still loads zooms with a plain wheel…
landed e540ca0 on master 2026-11-30: app: Norway picked with its eye is ringed and + zooms about it (b2wwd3)
landed 441fb5c on master 2026-11-30: app: the map's selection holds through a click on empty map, and + and − bring…
landed d83eeb8 on master 2026-11-30: app: + and − pan the selection to the middle of the map in view (b2wwd3)
jhf 2026-12-01 12:31: 'add zero to show all ... close this off'. Landed on master 94b19c19e (ff of review/b2wwd3-own-zoom-buttons, branch deleted): own ZoomControl (+/− buttons and keys centre the selection in the map in view, each press one step), 0 = the map's ⤢, hint 'To zoom: ⌘ + scroll / Pinch / Select, then + or − / 0 to show all'; temporary readout removed. Evidence: Firefox red for Canada (tmp/test-b2wwd3-canada-red.log) and the + key (tmp/test-b2wwd3-key-red.log), then green; final 19/19 Chromium, 11/11 Firefox (tmp/test-b2wwd3-final*.log), jest 714/714, branch CI success. Master CI in tmp/b2wwd3-master-ci3.log.
landed 351db0f on master 2026-11-30: app: the map's own + and − zoom in on the selected region every press (b2wwd3)
landed c3f1c22 on master 2026-12-01: app: a temporary readout on the map of the zoom, centre, selection and last +…
landed a808d8c on master 2026-12-01: app: the + and − keys on a focused map zoom in on the selection, as the buttons…
landed b577348 on master 2026-12-01: app: the 0 key on a focused map shows everything, as its ⤢ button does (b2wwd3)
landed 94b19c1 on master 2026-12-01: app: the map hint adds '0 to show all'; the temporary zoom readout is removed…
Master CI for 94b19c19e all green: Fast Tests, Go Test, Images, Harness Selftest, app build & lint, Push on master (13:11).
shipped in v2026.12.0 (8e86ab3)
## History
- 2026-11-30T00:58 todo -> doing/active (take)
- 2026-11-30T01:07 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-11-30T01:07 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-30T01:07 review 1 acknowledged by rabbit
- 2026-11-30T01:08 answered review, by rabbit, for hibiscus (doing/review -> doing/active):
  > review by rabbit
  looks right: the map row is the window less the measured top bar, the title and filters scroll above, and the hook re-measures as the bar mounts and wraps. The e2e test is red then green at all three sizes. One thing for the owner's look (check 2): with the cursor over the map, the wheel zooms the map rather than scrolling the page, so to reach the filters again you scroll from the title or the panel. Check it feels natural at 1366x768.
- 2026-11-30T01:08 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1)
- 2026-11-30T01:08 answer 1 acknowledged by hibiscus
- 2026-11-30T02:30 hibiscus read the answer: hug task note b2wwd3 "Wheel fix (owner 01:22 option A, MapLibre cooperative gestures) on review/b2wwd3-scroll-zoom 0857c29ac, served by :3031…"
- 2026-11-30T02:30 outcome 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-30T02:35 outcome 1 acknowledged by rabbit
- 2026-11-30T06:44 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-11-30T06:44 review 2 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-30T06:44 review 2 acknowledged by rabbit
- 2026-11-30T06:45 answered review, by rabbit, for hibiscus (doing/review -> doing/active):
  > review by rabbit
  looks right: cooperative gestures on every map in a scrolling page, off for the expanded unit map; the hint names Ctrl or ⌘ and lists each way to zoom; + and − zoom about the picked region or unit, else the last click, else the centre, through a capture-phase handler on MapLibre's own buttons. e2e covers the wheel (red scrollY 0), the expanded map, and the zoom-about drift (red 56 px). One thing before landing: the branch is behind master, and against origin/master it shows the dbmsxy and download files as removed, so merge master in first so they are not reverted.
- 2026-11-30T06:45 answer 2 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1)
- 2026-11-30T06:45 answer 2 acknowledged by hibiscus
- 2026-11-30T18:25 hibiscus read the answer: hug task note b2wwd3 "jhf 18:17: 'pan to the eye', take it all the way. Landed on master d83eeb8ac (ff of review/b2wwd3-scroll-zoom rebased o…"
- 2026-11-30T18:25 outcome 2 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-30T18:25 outcome 2 acknowledged by rabbit
- 2026-12-01T12:53 doing/active -> doing/waiting (wait)
- 2026-12-01T13:11 doing/waiting -> done (done); was doing_since: 2026-11-30T00:58; waiting_asked_by: hibiscus; waiting_on: master CI Fast Tests for 94b19c19e (tmp/b2wwd3-master-ci3.log); every other run green; waiting_since: 2026-12-01T12:53
