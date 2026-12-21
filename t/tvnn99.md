---
id: tvnn99
title: "Import job: analyse again after fixing the system"
state: "done"
type: feature
priority: ""
assignee: ["jcode-d"]
labels: []
rank: "zzzzzzzzzzzg"
created: 2026-12-20
updated: 2026-12-20
model: "claude-opus-4"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
held_by: ["jcode-d"]
done_at: "2026-12-20T21:59"
---

## Goal
After fixing the system, a user analyses an import job's rows again in one step, before anything is processed.

## Purpose
Owner, 2026-12-20, from 07z9tt: analysis serves a real purpose and writes nothing, so after fixing the system (an exemption, a code, a definition) the natural next step is to analyse the same rows again.

## Principle
Analysis and processing stay separate explicit steps. Analysing again keeps no history; comparing is done by duplicating the job. No partial re-analysis of a subset of rows, since rows depend on each other within a job.

## Details
Fixes can be an exemption (07z9tt), a code, or a definition. Candidates: (1) Analyse again in place: a waiting_for_review job goes back to analysing, its rows' errors, warnings and progress reset; one job, but the earlier result is lost unless kept, and every analysis step must be proven safe to run twice. (2) Duplicate and analyse again: public.import_job_clone_settings_and_upload makes a new job with the same rows; earlier errors stay on the old job; many jobs. (3) Hybrid: an 'Analyse again' button on the job page that duplicates, rejects the original and links the two (the new job names the one it replaces, the old one says replaced by), so one click, history kept and comparable, no new state in the import core.

## Depends on

## Acceptance
- [x] [Owner] Decide between analyse again in place, duplicate and analyse again, or the hybrid; record the answer in the notes
- [x] Analysing again replaces the earlier result and keeps nothing of it (owner chose A); comparing runs is done by duplicating the job with its rows, analysing the copy and comparing the two jobs
- [x] Analyse again is offered only before anything is written: a job waiting for review (or whose analysis failed); it resets every row's errors, warnings and progress and analyses all rows again, test red/green
- [x] The command palette offers 'Analyse again' for such a job, and making an exemption from a refused cell suggests it for that job
- [x] An all-green job waiting for review (review mode 'always') can be analysed again, shown in test 480

## Questions
- 2026-12-20T13:54 question 1 by hibiscus to jhf:
  Approve Analyse again? shots-1 (3 shots, README) at b22139317: a job waiting for review warns about two unknown sector codes (01); once they exist, the command palette offers 'Analyse again: all rows, replaces this analysis' next to the clone actions (02); after it, the same job has 4 OK rows and waits for review again, nothing processed (03). The database allows it only for a job waiting for review or whose analysis failed, and it uses the import definition as it is now. Test 480 shows the re-analysed job equals a fresh copy after a code fix and a definition fix. On yes: merge after 07z9tt, then the exemption flow suggests it.
  answered 2026-12-20T14:50 by jhf:
    For testing purposes, and for correctness testing I wonder if we should allow Analyse again even if all is green, as long as no processing has happened, and we are still waiting for review.

## Requests
- 2026-12-20T14:45 request 1 by jhf:
  Still missing the interaction with exemption for invalid identifiers, as suggested in the other ticket.
  resolved 2026-12-20T14:45 by hibiscus:
    Wired as 07z9tt check 17: after an exemption from a refused import cell, the cell suggests analysing the job again, with a button that opens the command palette on this job's Analyse again. The two tickets now ship together on one branch; tvnn99 check 4 is ticked when that lands, with shots in 07z9tt shots-5.

## Notes

Owner direction (console, 2026-12-20 18:00): Analyse again in place, restarting analysis for all rows (no subset: avoids dependency and change tracking). Available from the command palette, and suggested once an exemption has been made. Open: whether the earlier result is kept anywhere (check 2).

check 1: Owner chose in place, all rows, from the command palette and suggested after an exemption (console 18:00, see note)

Owner confirmed (18:01): only possible after analysis and before processing, i.e. waiting for review; never once processed. Check 2's 'earlier result stays visible' awaits his choice: A keep nothing, B a one-line summary of the earlier run on the job (hibiscus's pick), C per-row earlier errors.

Owner chose A (console 18:02): analysing again keeps nothing of the earlier result, the fewest side effects. Whoever wants to compare duplicates the job with its rows and analyses the copy, then compares the two jobs. Check 2 reworded to that.

Owner chose A (console 18:02): analysing again keeps no history, the fewest side effects. To compare, duplicate the job with its rows and analyse the copy, then compare the two jobs; keeping history would need secondary storage and change tracking, a new system. Check 2 reworded to that.

Owner (18:07): both paths stay possible, Analyse again (same job, no history) and duplicate with rows (new job, compare). Duplicate exists today via the command palette (public.import_job_clone_settings_and_upload).


file:01-job-before-analyse-again.png (119748 bytes, sha256:e7baf15a)
file:02-palette-offers-analyse-again.png (125341 bytes, sha256:9633577d)
file:03-job-after-analyse-again.png (113549 bytes, sha256:e8b3d7d9)
file:README.md (803 bytes, sha256:50fa1926)
check 2: b22139317: public.import_job_analyse_again drops the job's tables and loads its rows again, so nothing of the earlier analysis stays. Test 480 step 5 compares with a duplicate made by import_job_clone_settings_and_upload: no row differs and the job counters are equal. Both paths stay in the palette (shot 02).
check 3: b22139317: the database refuses (check_violation) approved, processing, finished (even with nothing processed), rejected, cancelled, failed while processing, analysing and waiting_for_upload. It allows waiting_for_review and a failed analysis (test 480 steps 6-7). All rows are analysed again with the definition as it is now. Red: tmp/tvnn99/480-red.out (function missing). Green: test 480, 449, 433, 471 and 438 pass. Shots 01/03 show 3 warnings become 0.
For 07z9tt check 15: after an exemption is made from a refused cell on the job's data page, call suggestAnalyseAgain() from app/src/lib/import-job-analyse-again.ts. It opens the palette with 'Analyse again' highlighted (event toggle-command-palette, detail.suggest), and the palette offers the item only when canAnalyseImportJobAgain(job) holds (waiting_for_review, or failed before processing and approval). The DB call is rpc('import_job_analyse_again', { job_id }). Check 4's palette half is done (shot 02); its exemption half waits for 07z9tt to call this.
Owner request 1 (2026-12-20): the exemption interaction is still missing. It is now 07z9tt check 17: after exempting from a refused import cell, the cell suggests analysing again with a button opening the palette on this job's Analyse again. tvnn99 ships together with 07z9tt on feat/07z9tt-exemptions (bug merges the branches and wires it).
CI on feat/tvnn99-analyse-again 1755248cc: app build & lint success (50668781356), PG Tests success (50668782863). The earlier b22139317 PG run failed only on 008, which needed the new SECURITY DEFINER function in its list; fixed in 7e36054b1 and 1755248cc.
Owner (answer 1): allow Analyse again even when all rows are green, as long as nothing is processed and the job waits for review. That is the rule already built: public.import_job_analyse_again and canAnalyseImportJobAgain allow any job in waiting_for_review, whatever its errors or warnings (an all-green job waits for review under review mode 'always'). New check: test 480 shows it for an all-green job.
check 4: shots-1 02 and shots-5 05: the palette offers Analyse again. An exemption from a refused cell suggests it (07z9tt 7a9b81e01, shots-5 04-06; e2e identifier-import-cell-exempt).
check 5: 6cba755c7: test 480 step 9 analyses an all-green job (review always, 0 errors, 0 warnings) again; it waits for review again, analysis_stop_at set, processing_start_at NULL, its row analysed/use. 480 passes.
Merged to master with 07z9tt at 246fb908b (2026-12-21).
Reflection (open, 2026-12-20, hibiscus): nothing: the owner's decisions were recorded as checks and the function's rule is stated in its comment.
landed b221393 on master 2026-12-20: feat(import): analyse a job again after fixing the system (tvnn99)
landed 7e36054 on master 2026-12-20: test(rls): register public.import_job_analyse_again as a checked SECURITY…
landed 1755248 on master 2026-12-20: test(rls): expected output and security report list…
landed 6cba755 on master 2026-12-20: test(import): an all-green job waiting for review is analysed again and waits…
landed 7a9b81e on master 2026-12-20: feat(identifiers): Add behind a button on the exemptions page; an exempted…
## History
- 2026-12-20T13:09 todo -> doing/active (take)
- 2026-12-20T13:54 doing/active -> doing/asked (ask)
- 2026-12-20T14:45 request 1 by jhf
- 2026-12-20T14:45 request 1 not delivered to jcode-d: no jcode session named jcode-d on this machine
- 2026-12-20T14:45 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-20T14:45 request 1 acknowledged by hibiscus
- 2026-12-20T14:45 resolved request 1 by hibiscus
- 2026-12-20T14:50 answered asked, by jhf, for hibiscus (doing/asked -> doing/active):
  > Approve Analyse again? shots-1 (3 shots, README) at b22139317: a job waiting for review warns about two unknown sector codes (01); once they exist, the command palette offers 'Analyse again: all rows, replaces this analysis' next to the clone actions (02); after it, the same job has 4 OK rows and waits for review again, nothing processed (03). The database allows it only for a job waiting for review or whose analysis failed, and it uses the import definition as it is now. Test 480 shows the re-analysed job equals a fresh copy after a code fix and a definition fix. On yes: merge after 07z9tt, then the exemption flow suggests it.
  For testing purposes, and for correctness testing I wonder if we should allow Analyse again even if all is green, as long as no processing has happened, and we are still waiting for review.
- 2026-12-20T14:50 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-20T14:51 answer 1 acknowledged by hibiscus
- 2026-12-20T15:38 doing/active -> doing/review (review)
- 2026-12-20T19:52 answered review, by hibiscus, for jcode-d (doing/review -> doing/active):
  > review by hibiscus
  looks right: checks 1-5 ticked with evidence (test 480 red/green, all-green case at step 9, palette and exemption suggestion shown in 07z9tt shots-5). It merges together with 07z9tt on the owner's approval of 07z9tt question 3.
- 2026-12-20T19:52 answer 1 in progress by hibiscus: hug task answer tvnn99 "looks right: checks 1-5 ticked with evidence (test 480 red/green, all-green case at step 9, palette and exemption sugge…"
- 2026-12-20T19:52 answer 2 not delivered to jcode-d: no jcode session named jcode-d on this machine
- 2026-12-20T21:59 doing/active -> done (done); was doing_since: 2026-12-20T13:09
