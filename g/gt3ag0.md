---
id: gt3ag0
title: "Time frames are named by one rule and grouped by the database"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzzf"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-4"
branch: "review/import-columns"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-01T22:03"
done_release: "v2026.12.1"
---

## Goal
Every time frame's name states its kind, and the database returns each frame's group and the group's explanation for the menu.

## Purpose
One concept, one name everywhere: today the fixed frame is called 'Frame 2025' under the heading 'Fixed frames', and the headings and their explanations live in the app apart from the names in the database.

## Principle
Names, groups and explanations are defined once, in public.time_frame, each with COMMENT ON; the app reads them and keeps no copy. Relative frames are the ones that move with the calendar (Live frame, Previous frame); fixed frames never move.

## Details
Owner 2026-12-01 17:46-18:12. public.time_frame returns name, group and group_explanation. Names: 'Live frame (2026)', 'Previous frame (2025)', 'Fixed frame (2025)' (was 'Frame 2025', format('Frame %s') in migration 20261110215056). Groups: 'Relative frames' holds Live frame and Previous frame; 'Fixed frames' holds the fixed frames. The menu groups by group in the view's order and shows group_explanation in the (i) (TimeFrameGroupHeading); app/src/lib/time-frame.ts TIME_FRAME_GROUPS is removed and every reader (menu, import pages, edit form, command palette) reads the view. The menu still leaves out a fixed frame whose equals_frame_ident is set. Lands with dbmsxy's review branch review/import-columns.

## Depends on

## Acceptance
- [x] A SQL test (443) asserts each frame's name, group and group_explanation from public.time_frame at app.current_date 2026-06-15
- [x] No 'Frame 20' name and no copy of the group headings or explanations remain in app/src, samples or docs outside doc/db (grep)
- [x] The Playwright test time-frame-menu-groups shows the two groups with their (i) texts and the frame names
- [x] [Owner] jhf views the menu and the upload page's frame line in Firefox and records approval or defects in Notes; approval closes the task, defects reopen it

## Notes


check 1: test/sql/440 asserts name/group/group_explanation at app.current_date 2026-06-15; red tmp/gt3ag0/red-440.out (column group does not exist), green in c0dbd2d07
check 2: c0dbd2d07: TIME_FRAME_GROUPS removed; grep 'Frame 20' in app/src samples doc test/sql app/tests (excl doc/db) empty; tests/e2e/time-frame-menu-groups.spec.ts 2 passed (search menu + import menu, groups, (i) texts, names)
rabbit 18:31: reviewed c0dbd2d07 (accepted), removed unused TimeFrameKind (109f96814). After rebase the SQL test is 443. Check 4 waits for the owner in Firefox.
Checks renumbered after the split: check 4 (owner in Firefox) waits for the owner. COMMENT ON evidence: migration 20261201181411 comments the view and its name, group and group_explanation columns; doc/db/view/public_time_frame.md shows them (c0dbd2d07).
rabbit 20:50 validation: (1) migration 20261201181411 down then up on a template clone (tmp/gt3ag0/roundtrip.sql/.log): down restores 'Frame 2025' and drops group/group_explanation; up gives back the same rows (0 differ at app.current_date 2026-06-15), the same column comments (0 differ), grants and security_invoker=on. (2) No copy of the headings or explanations in app/src; remaining kind checks are behaviour (find live frame, fixed-frame confirmation). (3) Firefox tab 165 on Norway copy: search menu shows 'Relative frames' with its (i) text from the view, Fixed frame (2025) left out (equals prev); establishments import menu lists Relative frames (Live, Previous) and Fixed frames (Fixed frame (2025)); upload page reads 'The data in this import is placed in the Live frame (2026), 2026-01-01 – Present.' Side finding: the palette clone spec left a job per run (fixed 55129c741); palette clone differs from import_job_clone, filed cpmwx2.
rabbit 20:57 validation 2: across 1 January (app.current_date 2026-12-31 -> 2027-01-01) names move to Live frame (2027), Previous frame (2026), Fixed frame (2026) with equals_frame_ident prev; groups stay contiguous because the view orders by kind (enum live, relative, fixed) then valid_from desc, and groupTimeFrames groups adjacent rows; all three readers pass the view's array unsorted. With many data years (302 expected) Fixed frames lists 2025..2015 newest first. Fresh template: 3 frames. A regular user reads group/group_explanation on all 3 rows; anon gets 401 as before. Logs tmp/gt3ag0/boundary.log, rls.log, empty-install.log.
rabbit 20:58 validation 3: command palette Create job > Legal Units (Job Provided Time) > Time frame lists 'Relative frames' (i) with Live frame (2026), Previous frame (2025) and 'Fixed frames' (i) with Fixed frame (2025) (Firefox tab 165, closed without creating a job). The edit form's panel uses the same groupTimeFrames/TimeFrameGroupHeading as the import page checked at 20:46; jest time-frame*/field-timeline suites pass. The menu with a visible fixed frame (Fixed frame (2023)) is asserted by time-frame-selector.test.tsx.
rabbit 21:00 validation 4: at 55129c741, ./sb types generate and ./dev.sh generate-doc-db leave the tree unchanged (time_frame types and doc/db/view/public_time_frame.md in sync); tests 443, 355, 302 pass on today's date.
check 4: Owner approved in Firefox 2026-12-01 22:02 (review of the branch incl. the frame line 'placed in the Live frame (2026)'); approval recorded, closes the task.
Reflection (open, 2026-12-01, rabbit): The worker brief said 'Do not tick 3' while the split later made the owner check number 4; numbering checks in briefs drifts when checks are split. Otherwise nothing.
rabbit 23:06, from hibiscus's finding: public.time_frame was the only view whose printed definition changed when recreated from pg_get_viewdef (unnamed UNION branch columns), so doc/db flipped between migrated and restored DBs. Unreleased 20261201181411 now names every column in every branch; new fast test 019_every_view_prints_the_same_after_recreation_from_its_print red on the old migration (tmp/tfview/019-red.out), green after.
landed 1505470 on master 2026-12-01: time_frame: frames named by kind, grouped and explained by the view (gt3ag0)
landed d256db5 on master 2026-12-01: app: TimeFrameKind, unused since the view groups the frames, is removed (gt3ag0)
landed aa2f1dd on master 2026-12-01: test: the branch's tests run after master's review modes; 438-440 renumbered…
landed 862a4c9 on master 2026-12-01: db, test: public.time_frame names every column of every UNION branch, so it…
landed 9991e67 on master 2026-12-01: app: the branch's e2e specs start jobs with master's startImportJob and…
shipped in v2026.12.1 (1505470)
## History
- 2026-12-01T18:13 todo -> doing/active (take)
- 2026-12-01T20:27 handed to rabbit: swan's session ended (closed 2026-12-01 19:13)
- 2026-12-01T22:03 doing/active -> done (done); was doing_since: 2026-12-01T18:13
