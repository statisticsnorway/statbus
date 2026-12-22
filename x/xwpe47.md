---
id: xwpe47
title: "Unit Update row for a unit not yet valid fails processing with an FK error"
state: "doing"
type: bug
priority: ""
assignee: ["jcode-a"]
labels: ["import-bugs","next-release"]
rank: "000000000003"
created: 2026-12-21
updated: 2026-12-21
stage: "asked"
doing_since: "2026-12-21T18:25"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
held_by: ["jcode-a"]
asked_what: "**Merge xwpe47 now, or finish the whole FOR PORTION OF rule first?**\n\nBranch xwpe47-unit-not-yet-valid at aedb0ee9d, PG Tests 50959980196 passed, not merged. Done: in a Unit Update, a row that reaches before its unit's start or past its end applies over the part the unit covers. A row over a hole is refused, with the gap's dates.\n\nTwo things would complete the rule:\n- a row over a hole applies on both sides of it (three procedures change: location, contact, statistics, which other imports use too);\n- Update only on legal units clips to the unit's life, where 2tsdqp refuses today.\n\nThe options:\n- **A. Merge now,** and make those two a follow-up ticket tagged next-release.\n- **B. Finish both on this branch,** then merge once.\n- **C. Merge now and leave it there:** a hole stays refused, and Update only keeps 2tsdqp's refusal.\n\nCorrection: the 'about a day' in the notes was too high for agent work. The start/end change took ram about 8 minutes including the 72 import tests, so the two together are more like 1 to 1.5 hours, of which PG Tests on GitHub take about 31 minutes.\n\nI recommend A. The crash fix lands now, and the change to the shared procedures gets its own review."
asked_for: "jhf"
asked_since: "2026-12-22T14:19"
asked_by: "hibiscus"
---

## Goal
A Unit Update row whose unit is not valid for the whole job time frame is refused in analysis with a clear reason, not a processing crash.

## Purpose
On slot b (giraffe, 2026-12-21) job 35 failed the whole job in processing with a foreign-key error; the user sees a failed job instead of one refused row with a reason.

## Principle
Analysis refuses what processing cannot do, with a reason on the row (as 2tsdqp: analysis refuses rows processing would fail); processing never fails a job for a row-level data condition.

## Details
Slot b, branch feat/8p81cc-unit-update-ui at 276b5249e. Job 35, Unit Update (Job Provided Time), time frame Live frame (2026) 2026-01-01 to present, 2 rows, analysis 2 ok, then state failed: import_job.error processing_failed step physical_location, detail 'Key is not present in table "establishment".', from temporal_merge's INSERT of the location over 2026-01-01..infinity. The file named establishment id 1 (ident 811545082), whose valid_range starts 2026-11-07, so the location's range starts before its establishment exists. Rerun with another establishment (job 38) finished. Likely the same for a legal unit and for Legal Units/Establishments Update-only jobs; to be checked. Shot: 8p81cc shots-2/10-jobs-list.png (job 35 Failed).

## Depends on

## Acceptance
- [x] The cause is recorded with a reproduction (a SQL test with a Unit Update job naming a unit whose validity starts after the job's valid_from)
- [x] That SQL test shows the row refused in analysis with a reason naming the unit's start date, and the job finishing for its other rows; red before the fix, green after
- [ ] The same holds for an Update-only Legal Units job (SQL test)
- [ ] Every gap between the job's time frame and the unit's validity is handled, not only a late start (owner 2026-12-21: 'fix the full gap'): a unit that starts after the job's valid_from, ends before its valid_to, or has a hole in its validity inside the frame; a SQL test per case shows the row refused in analysis with a reason naming the uncovered period, red before and green after

## Questions
- 2026-12-21T17:57 question 1 by hibiscus to jhf:
  **Next release?** xwpe47: a Unit Update row for a unit that is not valid yet fails the whole job with a foreign-key error.
  
  giraffe found it while taking 8p81cc's shots. Job 35 (shot 10) named an establishment valid from 2026-11-07 in a job whose time frame starts 2026-01-01. Analysis passed both rows, and then processing failed the job on the location insert. It probably affects Update-only jobs too.
  - **A. Yes, tag next-release:** analysis refuses such a row with its reason, and the rest of the job finishes. That needs a SQL test red then green, on slot a.
  - **B. Wait:** a user meets a failed job and has to guess why.
  
  I recommend A. It's the same kind of fix as 2tsdqp (analysis refuses what processing would fail), and the new Unit Update invites exactly such files.
  answered 2026-12-21T18:24 by jhf:
    A
- 2026-12-21T18:28 question 2 by hibiscus to jhf (check 4):
  **'Fix the full gap': refuse the row, or apply it over the part the unit covers?**
  
  ram has written failing tests (test 486) for all three gaps: a late start, an early end, and a hole inside the time frame. What the code allows:
  - **A. Refuse the row in analysis,** naming the period the unit does not cover; the rest of the job finishes. This covers all three gaps with one check in analyse_external_idents, next to the existing Update-only refusal. ram is building this now, per your first answer.
  - **B. Apply the row over the part the unit covers:** clip its range to the unit's validity. That works for a late start or an early end. A hole needs the row split into several ranges, which the per-row merge does not do today, so it is a bigger change.
  - **C. B for a late start and an early end, A for a hole.**
  
  I recommend A. It is one rule for all gaps, and the user sees exactly which period was not covered.
  answered 2026-12-22T13:46 by hibiscus:
    Recorded by hibiscus from the console, jhf 2026-12-22 02:56: 'These are the semantics of UPDATE FOR PORTION OF - but for a related table. So B is the sensible choice.' B for a late start and an early end (built, aedb0ee9d). For a hole he suggested A but had not settled it; the remaining scope is asked as a new question.
- 2026-12-22T13:46 question 3 by hibiscus to jhf:
  **Merge xwpe47 now, or finish the whole FOR PORTION OF rule first?**
  
  Branch xwpe47-unit-not-yet-valid at aedb0ee9d, PG Tests 50959980196 passed, not merged. Done: in a Unit Update, a row that reaches before its unit's start or past its end applies over the part the unit covers. A row over a hole is refused, with the gap's dates.
  
  Two things would complete the rule:
  - a row over a hole applies on both sides of it (three procedures change: location, contact, statistics, which other imports use too);
  - Update only on legal units clips to the unit's life, where 2tsdqp refuses today.
  
  The options:
  - **A. Merge now,** and make those two a follow-up ticket tagged next-release.
  - **B. Finish both on this branch,** then merge once.
  - **C. Merge now and leave it there:** a hole stays refused, and Update only keeps 2tsdqp's refusal.
  
  Correction: the 'about a day' in the notes was too high for agent work. The start/end change took ram about 8 minutes including the 72 import tests, so the two together are more like 1 to 1.5 hours, of which PG Tests on GitHub take about 31 minutes.
  
  I recommend A. The crash fix lands now, and the change to the shared procedures gets its own review.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 4 by hibiscus to jhf:
  **Merge xwpe47 now, or finish the whole FOR PORTION OF rule first?**
  
  Branch xwpe47-unit-not-yet-valid at aedb0ee9d, PG Tests 50959980196 passed, not merged. Done: in a Unit Update, a row that reaches before its unit's start or past its end applies over the part the unit covers. A row over a hole is refused, with the gap's dates.
  
  Two things would complete the rule:
  - a row over a hole applies on both sides of it (three procedures change: location, contact, statistics, which other imports use too);
  - Update only on legal units clips to the unit's life, where 2tsdqp refuses today.
  
  The options:
  - **A. Merge now,** and make those two a follow-up ticket tagged next-release.
  - **B. Finish both on this branch,** then merge once.
  - **C. Merge now and leave it there:** a hole stays refused, and Update only keeps 2tsdqp's refusal.
  
  Correction: the 'about a day' in the notes was too high for agent work. The start/end change took ram about 8 minutes including the 72 import tests, so the two together are more like 1 to 1.5 hours, of which PG Tests on GitHub take about 31 minutes.
  
  I recommend A. The crash fix lands now, and the change to the shared procedures gets its own review.

## Notes


Owner 2026-12-21 23:27 (console): 'in that unit update row you need to fix the full gap. That's implied in the ticket.' Read by hibiscus as: every part of the job's time frame the unit does not cover (late start, early end, a hole in between), not only the late-start case; check 4 added. Owner may correct this reading.
Owner 2026-12-22 02:56 (console, after the worked example): 'These are the semantics of UPDATE FOR PORTION OF, but for a related table. So B is the sensible choice.' A late start or early end applies the row over the part the unit covers. The hole: owner suggests A (refuse; uncommon and weird) but asks whether B for a hole is really hard; ram sizes it from the code before the choice is final.
ram 02:59 (from the code): each process step feeds temporal_merge from an updatable temp view over the data table, one source row per data row (doc/db/procedure/import_process_location(...).md:131-150, merge 186-201; contact and statistical_variables the same). So B for a late start or early end is a narrowing of the row's valid range in analysis, about as small as A, in one place (analyse_external_idents). B for a hole needs a materialised source table per step (location, contact, stats) with one row per covered segment and identity/feedback mapped back: 3 procedures, about a day with tests, more risk. A for a hole: done, about 40 lines. A Unit Update writes no unit row; in a Legal Units job, a row reaching outside the unit's versions is refused by analyse_legal_unit unless it gives a name (2tsdqp), import_analyse_legal_unit(...).md:144-178.
check 1: test/sql/486 on branch xwpe47-unit-not-yet-valid (aedb0ee9d): on master schema the Unit Update job fails in processing with location_legal_unit_id_valid FK (tmp/xwpe47/red.log, red-486.diff in slot a)
jcode-a: owner chose B for start/end: Unit Update rows are narrowed to the unit's covered stretch in analyse_external_idents (486.1: late units written from 2025-06-01, ending unit until 2025-05-31). Gap inside the row: refused with unit_not_valid naming the gap, pending owner choice. Update-only LU job already refused all three by 2tsdqp name_raw. 486 + all 72 4xx green locally; doc/db regenerated. Committed aedb0ee9d on branch, not pushed yet.
check 2: PG Tests run 50959980196 on aedb0ee9d (branch xwpe47-unit-not-yet-valid): status completed, conclusion success. Test 486.1 is red on the master schema (Unit Update job fails with location_legal_unit_id_valid FK, tmp/xwpe47/red.log and red-486.diff in slot a) and green after. Per owner B, a late-start row is narrowed to the unit's stretch instead of refused, and the job finishes
jcode-a: narrowing rule: in analyse_external_idents (mode generic_unit, operation update) the row's valid_from/valid_until/valid_to become the row's time intersected with the unit's versions when that is one stretch. A row the unit covers nowhere or with a gap inside is refused (unit_not_valid). Gap reason: 'This legal unit has no version from 2025-03-01 to 2025-05-31, between its versions in the row's time. A Unit Update changes one stretch of a unit: split the row's time at the gap.' No cover at all: 'This <unit> has no version from A to B, the row's whole time. It is valid from S. A Unit Update changes a unit only where it exists: choose a time frame within the unit's versions.' PG Tests 50959980196 success. Check 3 wording left to hibiscus.
## History
- 2026-12-21T17:57 todo -> todo/design (ask)
- 2026-12-21T18:24 answered design, by jhf, for hibiscus (todo/design -> todo/ready):
  > **Next release?** xwpe47: a Unit Update row for a unit that is not valid yet fails the whole job with a foreign-key error.
  >
  > giraffe found it while taking 8p81cc's shots. Job 35 (shot 10) named an establishment valid from 2026-11-07 in a job whose time frame starts 2026-01-01. Analysis passed both rows, and then processing failed the job on the location insert. It probably affects Update-only jobs too.
  > - **A. Yes, tag next-release:** analysis refuses such a row with its reason, and the rest of the job finishes. That needs a SQL test red then green, on slot a.
  > - **B. Wait:** a user meets a failed job and has to guess why.
  >
  > I recommend A. It's the same kind of fix as 2tsdqp (analysis refuses what processing would fail), and the new Unit Update invites exactly such files.
  A
- 2026-12-21T18:24 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-21T18:24 answer 1 acknowledged by hibiscus
- 2026-12-21T18:25 todo/ready -> doing/active (take)
- 2026-12-21T18:27 hibiscus read the answer: hug task set xwpe47
- 2026-12-21T18:28 doing/active -> doing/asked (ask)
- 2026-12-22T13:46 answered asked (question 2, check 4), by hibiscus, for hibiscus (doing/asked -> doing/active):
  > **'Fix the full gap': refuse the row, or apply it over the part the unit covers?**
  >
  > ram has written failing tests (test 486) for all three gaps: a late start, an early end, and a hole inside the time frame. What the code allows:
  > - **A. Refuse the row in analysis,** naming the period the unit does not cover; the rest of the job finishes. This covers all three gaps with one check in analyse_external_idents, next to the existing Update-only refusal. ram is building this now, per your first answer.
  > - **B. Apply the row over the part the unit covers:** clip its range to the unit's validity. That works for a late start or an early end. A hole needs the row split into several ranges, which the per-row merge does not do today, so it is a bigger change.
  > - **C. B for a late start and an early end, A for a hole.**
  >
  > I recommend A. It is one rule for all gaps, and the user sees exactly which period was not covered.
  Recorded by hibiscus from the console, jhf 2026-12-22 02:56: 'These are the semantics of UPDATE FOR PORTION OF - but for a related table. So B is the sensible choice.' B for a late start and an early end (built, aedb0ee9d). For a hole he suggested A but had not settled it; the remaining scope is asked as a new question.
- 2026-12-22T13:46 answer 2 not delivered to jcode-a: no jcode session named jcode-a on this machine
- 2026-12-22T13:46 doing/active -> doing/asked (ask)
- 2026-12-22T14:19 answered asked (question 3), by hibiscus, for hibiscus (doing/asked -> doing/active):
  > **Merge xwpe47 now, or finish the whole FOR PORTION OF rule first?**
  >
  > Branch xwpe47-unit-not-yet-valid at aedb0ee9d, PG Tests 50959980196 passed, not merged. Done: in a Unit Update, a row that reaches before its unit's start or past its end applies over the part the unit covers. A row over a hole is refused, with the gap's dates.
  >
  > Two things would complete the rule:
  > - a row over a hole applies on both sides of it (three procedures change: location, contact, statistics, which other imports use too);
  > - Update only on legal units clips to the unit's life, where 2tsdqp refuses today.
  >
  > The options:
  > - **A. Merge now,** and make those two a follow-up ticket tagged next-release.
  > - **B. Finish both on this branch,** then merge once.
  > - **C. Merge now and leave it there:** a hole stays refused, and Update only keeps 2tsdqp's refusal.
  >
  > Correction: the 'about a day' in the notes was too high for agent work. The start/end change took ram about 8 minutes including the 72 import tests, so the two together are more like 1 to 1.5 hours, of which PG Tests on GitHub take about 31 minutes.
  >
  > I recommend A. The crash fix lands now, and the change to the shared procedures gets its own review.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 answer 3 not delivered to jcode-a: no jcode session named jcode-a on this machine
- 2026-12-22T14:19 doing/active -> doing/asked (ask)
