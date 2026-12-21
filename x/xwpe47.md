---
id: xwpe47
title: "Unit Update row for a unit not yet valid fails processing with an FK error"
state: "doing"
type: bug
priority: ""
assignee: ["jcode-a"]
labels: ["import-bugs","next-release"]
rank: "zzzzzzzzzzzz"
created: 2026-12-21
updated: 2026-12-21
stage: "active"
doing_since: "2026-12-21T18:25"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
held_by: ["jcode-a"]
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
- [ ] The cause is recorded with a reproduction (a SQL test with a Unit Update job naming a unit whose validity starts after the job's valid_from)
- [ ] That SQL test shows the row refused in analysis with a reason naming the unit's start date, and the job finishing for its other rows; red before the fix, green after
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

## Notes


Owner 2026-12-21 23:27 (console): 'in that unit update row you need to fix the full gap. That's implied in the ticket.' Read by hibiscus as: every part of the job's time frame the unit does not cover (late start, early end, a hole in between), not only the late-start case; check 4 added. Owner may correct this reading.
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
