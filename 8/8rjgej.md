---
id: 8rjgej
title: "Mark an in-use region code missing: one explicit step, then upload"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzxj"
created: 2026-12-17
updated: 2026-12-17
model: "claude-opus-4"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-19T15:08"
---

## Goal
A country can mark an in-use code such as 99 missing through one guided UI step; a scripted upload is refused until that step is done.

## Purpose
Owner 2026-12-17: most countries start simple (no kind), import units on 99, and only later turn on Advanced and set 99 missing; the guard admin.region_missing_is_unused then refuses the upload with no way forward.

## Principle
Lego: simple, composable pieces, nothing automatic behind the user's back. The database keeps refusing kind=missing on a region in use. A separate, explicit operation moves the units on that code to no region (as an import of a missing code would: domestic country kept, recorded in history). The UI composes the two: it warns, then runs the move and the upload on the user's confirmation. A script gets a clear refusal naming the operation to run first.

## Details
Today: admin.region_missing_is_unused (5necw2, migration 20261217164611) raises when a region in use becomes missing; admin.location_region_is_not_missing stops a location naming a missing code. New: a function (name to settle, e.g. public.region_release_units(path)) that sets region_id to NULL on the locations using that region, keeping country_id (domestic), through the normal temporal path so history and derived tables update; granted to admins. The refusal's message names it and the unit count. Upload Regions preview: a row turning an in-use region missing shows 'N units use 99 Uoppgitt; marking it missing moves them to no region' with a confirm that runs the release, then the upload. Tests: SQL red/green for the refusal message and the release; e2e for the preview warning and the confirmed path.

## Depends on

## Acceptance
- [x] SQL: uploading kind=missing for an in-use code is refused with a message naming the release operation and the unit count
- [x] SQL: the release operation moves those units to no region in the domestic country, visible in their history, and then the upload succeeds
- [x] Upload Regions preview warns with the unit count and, on confirmation, releases then uploads; e2e red before, green after
- [x] The owner reviews screenshots of the warning and the result

## Questions
- 2026-12-18T22:08 question 1 by hibiscus to jhf (show shots/01-upload-warns-units-use-99-and-names-the-move.png):
  Approve to merge? Branch feat/8rjgej-release-region at c88d57996, 4 shots with README. Upload Regions sees that 2 units use 99 Uoppgitt, says marking it missing moves them to no region, and the button reads 'Move 2 units to no region and upload' (01); each unit keeps Norway, its History records the move with who and when (02, 03); 99 is then Missing (04). A script without the step is refused, naming the step and the unit count. The move is its own admin-only operation, public.region_release_units, so nothing moves behind anyone's back. One edge: if the upload fails after the move, the units stay moved and 99 stays regular; uploading again finishes it. On yes: rebase, regenerate types, tests, merge, CI.
  answered 2026-12-19T14:26 by jhf:
    This is according to the design. Your caveat is, of course. The thing, if you are preparing data, then the data preparation happens. If you then fail to upload the data that you prepared for, that is on you. Through the web UI, we're going to do it, and the advice is going to be consistent, right? So I think that there is no shared upload and move function, which is the Lego principles. We can't have both, as far as I can tell. We could using SQL and a transaction, but we're not gonna advise towards doing that, but any agent who wanted to could, of course.

## Notes


file:shots/01-upload-warns-units-use-99-and-names-the-move.png (167298 bytes, sha256:06865bb8)
file:shots/02-unit-history-records-the-move.png (82823 bytes, sha256:0c2cbe79)
file:shots/03-unit-has-no-region-in-the-domestic-country.png (123617 bytes, sha256:478dac9f)
file:shots/04-regions-99-is-missing.png (104486 bytes, sha256:8b93ee35)
file:shots/README.md (881 bytes, sha256:28f97dd7)
check 1: c88d57996: test/sql/479.1 refusal reads 'Region 99 is used by 2 unit(s) ... Run public.region_release_units('99') first ...'; red on master's guard (old location-count message, no step), green after; 469.10 updated
check 2: c88d57996: 479.2-479.4: region_release_units('99') returns 2, both units' locations get no region with country NO kept and edit_comment 'Region 99 Uoppgitt released to no region'; statistical_unit last_edit_comment shows it (history) and missing_region holds; then 99,missing uploads
check 3: c88d57996: e2e upload-regions-release-in-use-missing red on master's UI (no warning element), green after, with upload-regions-button and -advanced (3 passed); tsc 0, lint 0 errors, jest 791
Owner 2026-12-19 (answer 1): approved; as designed. The move and the upload stay separate pieces (lego): preparing the data is one step, uploading it another, and a failed upload after the move is the uploader's to finish by uploading again. The web UI composes them with consistent advice. No combined move-and-upload function; an agent could wrap both in one SQL transaction, but we do not advise it.
check 4: jhf approved 2026-12-19 (answer 1) from shots/01-04
landed 80f5f06 on master 2026-12-19: regions: an in-use code becomes missing after an explicit release of its units…
landed 14d6a2c on master 2026-12-19: app: upload-regions reads region_unit_count and calls region_release_units…
Merged 14d6a2c99 (rebased 80f5f06e2 + generated types commit). Local: tsc 0, lint 0 errors, jest 791; branch test files 406 416 422 424 459 460 469 479 ok; ./dev.sh test pg 147/148 with 016 failing only because statbus-a-db mounts ~/ssb/statbus_a (07z9tt types); e2e advanced+button pass, release spec needs 8rjgej UI (3047 serves 07z9tt). CI all green: PG Tests 50531511777, Browser Specs 50531511710, Go Test 50531062970, app build 50531062992, Images 50531063017. Slot a DB rollback: ~/ssb/statbus_a-8rjgej/tmp/8rjgej/journal.md
Reflection (open, 2026-12-19, daisy): The brief said to use slot a's containers and its dev server, but statbus-a-db mounts ~/ssb/statbus_a (07z9tt) at /statbus and port 3047 serves that checkout too. So ./dev.sh test pg ran 07z9tt's test files (016 failed) and the release e2e ran against 07z9tt's UI. I ran this branch's own test files with a pg_regress script against a copied test dir (tmp/8rjgej/run-branch-tests.sh) and relied on CI Browser Specs for the UI spec. The test run also rewrote 3 tracked explain/perf files in statbus_a, which I restored. Also, postgrest-js does not see region_unit_count as a computed field because our generator leaves it out of the Row type, so the select still needs a cast; the row type now comes from the generated function.
## History
- 2026-12-18T21:56 todo -> doing/active (take)
- 2026-12-18T22:07 doing/active -> doing/review (review: sunflower ticked the last own check)
- 2026-12-18T22:07 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_test; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-18T22:08 doing/review -> doing/asked (ask); was review_by: hibiscus; review_since: 2026-12-18T22:07
- 2026-12-18T22:08 handed to hibiscus: sunflower's session went silent (last seen 2026-12-08 22:28)
- 2026-12-19T14:26 answered asked, by jhf, for hibiscus (doing/asked -> doing/active):
  > Approve to merge? Branch feat/8rjgej-release-region at c88d57996, 4 shots with README. Upload Regions sees that 2 units use 99 Uoppgitt, says marking it missing moves them to no region, and the button reads 'Move 2 units to no region and upload' (01); each unit keeps Norway, its History records the move with who and when (02, 03); 99 is then Missing (04). A script without the step is refused, naming the step and the unit count. The move is its own admin-only operation, public.region_release_units, so nothing moves behind anyone's back. One edge: if the upload fails after the move, the units stay moved and 99 stays regular; uploading again finishes it. On yes: rebase, regenerate types, tests, merge, CI.
  This is according to the design. Your caveat is, of course. The thing, if you are preparing data, then the data preparation happens. If you then fail to upload the data that you prepared for, that is on you. Through the web UI, we're going to do it, and the advice is going to be consistent, right? So I think that there is no shared upload and move function, which is the Lego principles. We can't have both, as far as I can tell. We could using SQL and a transaction, but we're not gonna advise towards doing that, but any agent who wanted to could, of course.
- 2026-12-19T14:26 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T14:26 answer 1 acknowledged by hibiscus
- 2026-12-19T14:26 hibiscus read the answer: hug task note 8rjgej "Owner 2026-12-19 (answer 1): approved; as designed. The move and the upload stay separate pieces (lego): preparing the …"
- 2026-12-19T15:08 doing/active -> done (done); was doing_since: 2026-12-18T21:56
