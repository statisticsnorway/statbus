---
id: xa7vcn
title: "Import data page shows every warning, also those with no value"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: ["dev-demo"]
rank: "zzzzzzzzzzp"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-19T14:21"
---

## Goal
Each warning stored for an import row shows on the job's data page, as in the Excel download, and the column it is about is marked.

## Purpose
Owner 2026-12-02: job 16 on dev counts 821 warnings, but rows whose only warning is a missing region show an empty Warnings cell, so the page and the download disagree about the same stored table.

## Principle
Display only; the warning rules stay as they are (a location needs a country or a region; a region implies the domestic country; a domestic location without a region is warned). The page reads the same warnings jsonb the download does and leaves nothing out.

## Details
Cause: app/src/components/import/ErrorDisplay.tsx filters out entries whose value is null or empty; import_analyse_location stores a missing region as {"physical_region_code_raw": null} (doc/db/function/import_analyse_location). Fix: show such an entry as '<column>: missing'. Mark the cell the warning is about in that row only (warning keys are data columns; the page maps physical_region_code_raw to the Physical Region column). The column header stays as it is: its warning triangle already means a job-level column warning (import_job.warning: a file column that was not imported), so a row warning must not reuse it (owner 2026-12-02 14:15).

## Depends on

## Acceptance
- [x] A Playwright test imports a row whose only warning is a missing region and sees 'Physical region' with 'missing' in its Warnings cell, failing before the fix
- [ ] ~~In that test the Physical Region column header and the warned row's region cell carry the warning colour~~ (not relevant: Owner 14:15: the header keeps its meaning (job-level column warning); only the warned row's cell is marked, hibiscus, 2026-12-02)
- [ ] ~~On dev job 16, rows 142, 143 and 149 show both their birth-date and their region warning, as in the Excel download~~ (not relevant: Restated as post-fix verification, hibiscus, 2026-12-02)
- [x] In that test the warned row's Physical Region cell carries the warning colour, and a row without that warning does not
- [x] [Owner] jhf imports dev-missing-region-check.csv as Establishments on dev (rc.05 has the fix) and sees on the job's data page the 'Without Region check' row's Warnings cell read physical region 'missing' and its Physical Region cell marked, the other row unmarked, as the Excel download shows; recorded as his tick here
- [x] [Owner] jhf sees the missing-region cell's clickable amber icon (from gwn5mm, on master since 11ff58779) open its message: first in shots from a slot running master, then on dev once the next RC is deployed; recorded as his tick here
- [x] The row's Warnings cell, expanded, names the column with its message ('physical_region_code' over 'missing'); the cell's own icon message reads only 'missing', since it opens on that column (shots/02 on dev, shots-2/02 on master)

## Requests
- 2026-12-18T18:58 request 1 by jhf:
  So is this deployed to dev and can be checked?
  resolved 2026-12-18T19:00 by hibiscus:
    Yes, it can be checked: dev runs v2026.12.2-rc.05, which contains the fix (b17a010da, in every RC since rc.02). Job 16 no longer exists on dev (dev was reset on 2026-12-08), and none of today's dev jobs has a row warned for a missing region, so check 5 now uses a 2-row file attached here, dev-missing-region-check.csv: two establishments under dev's legal unit 2200019, one with no region. Import it as Establishments on dev; the 'Without Region check' row should show physical region 'missing' with its Physical Region cell marked.
- 2026-12-18T19:08 request 2 by jhf:
  Can you do this in dev and add screenshots here? Or a live link I can check.
  resolved 2026-12-18T19:36 by hibiscus:
    Done on dev (rc.05): job 29, https://dev.statbus.org/import/jobs/import_job_29/data, imported from dev-missing-region-check.csv unchanged. The 'Without Region check' row's Warnings cell reads 'missing' and, expanded, names physical_region_code; its Physical Region cell is marked amber; the 'With Region check' row is unmarked; the Excel warnings download holds the same warning. Shots 01, 01b, 02, 03 with README attached as 'shots'. On rc.05 the marked cell has no clickable triangle yet: that comes with gwn5mm (merging now). Job 29 waits for review, which holds later imports on dev until it is rejected or approved.
- 2026-12-19T08:45 request 3 by jhf:
  It looks good, but I need to see the icon you can click as well, after it lands on master through other tasks.
  resolved 2026-12-19T08:45 by hibiscus:
    The clickable icon came with gwn5mm, which is on master since 11ff58779 (not yet on dev, which runs rc.05). New check 6: shots of the same two-row import on a slot running master, showing the icon on the missing-region cell and its message opened, attached here; then you see it live on dev after the next RC.
- 2026-12-19T08:46 request 4 by jhf:
  dev takes master, we don't need another RC for that - surely.
  resolved 2026-12-19T08:46 by hibiscus:
    Checked: dev takes release candidates, not master. Rung 6 of doc/release-ladder.md: the release orchestrator dispatches deploy-to-dev for an rc tag; dev runs v2026.12.2-rc.05 (f09c1d9e, 2026-12-03) and its last deploy was that day. AGENTS.md also says to deploy named release candidates, never master's untagged tip. deploy-to-dev can take any commit by dispatch (input sha), so it is possible; asked you whether to do it. Meanwhile the slot-a shots (check 6) show master's icon.
- 2026-12-19T14:17 request 5 by jhf:
  I think this job is done, except I need to know that the warning reads with the column name, while the column message reads without its own column name. I didn't see the screenshot of the warning itself. That's all I'm missing to approve this task, I think.
  resolved 2026-12-19T14:18 by hibiscus:
    Both are on the ticket and behave as you describe. shots/02-warning-expanded.png (dev rc.05): the row's Warnings cell expanded reads 'physical_region_code' over 'missing'. shots-2/02-icon-clicked-message.png (master, slot a): the Physical Region cell's icon opens 'missing' alone. Added as check 7; asked you to approve with shots/02 shown.

## Questions
- 2026-12-19T08:46 question 1 by hibiscus to jhf:
  Dev takes release candidates, not master: the orchestrator deploys an rc tag there (rung 6), dev runs rc.05 from 2026-12-03, and AGENTS.md says never to deploy master's untagged tip. deploy-to-dev can take a named commit by dispatch, so I can put master (with gwn5mm, the icon) on dev now. Do it, making dev a master canary from now on, or wait for the next RC?
  answered 2026-12-19T14:21 by jhf:
    Wait for the next RC
- 2026-12-19T08:51 question 2 by hibiscus to jhf (show shots-2/02-icon-clicked-message.png):
  The clicked icon on a missing-region cell says only 'missing' (shot 02). It opens on the Physical Region cell, so I think that is clear. Keep it, or say 'Physical region: missing'?
  answered 2026-12-19T14:21 by jhf:
    keep it, approved
- 2026-12-19T14:18 question 3 by hibiscus to jhf (show shots/02-warning-expanded.png):
  Approve? This shot is the warning itself: the row's Warnings cell expanded names the column, 'physical_region_code', over 'missing'. The cell's own icon (shots-2/02-icon-clicked-message.png, master) opens 'missing' alone, as it sits on Physical Region. Ticking checks 5-7 closes the task.
  answered 2026-12-19T14:20 by jhf:
    approved

## Notes


Job 38 (Morocco sample on slot test, owner 15:41): the 7 unused columns have no data table columns and no row warnings (tmp/job38-check.txt). Count quirk filed as its own task (owner 15:45: finish what is open first).


check 1: b17a010da: e2e import-data-shows-every-warning sees the missing-region warning ('missing', expanded names physical_region_code); red on the old display (tmp/xa7vcn-red.log: expected /missing/), green Chromium+Firefox on f86a9389e (tmp/xa7vcn-green2-*.log)
check 4: b17a010da: same e2e: the Without Region row's Physical Region cell has data-cell-warning, the With Region row's has none; green Chromium+Firefox
Check 5 needs the fix deployed to dev (next RC); then compare job 16 rows 142/143/149 with the Excel download.
landed b17a010 on master 2026-12-02: app: the import data page shows every warning, also one with no value, and marks…
landed 0dcf350 on master 2026-12-02: app: prettier on the import data page change (xa7vcn)
Where it stands: landed; left is observing the warning list on dev, queued for the owner's go (coordinator queue item 10).
where it stands: landed; waits to be observed on dev (queue item 10 with vcbb8d).
cactus 2026-12-18: the e2e import-data-shows-every-warning fails on slot a only, because slot a's database has the 07z9tt tax_ident rule (digits exactly 9 + mod11) applied for screenshots, and the spec's tax_idents break it. On a fresh database (CI) the rule is not set. Make the spec use valid check-digit numbers so it does not depend on a slot's rules.
file:dev-missing-region-check.csv (241 bytes, sha256:aa44f3fe) Check file for dev: 2 establishments under legal unit 2200019, one without a region
Request 2 (owner, 2026-12-18): do the dev check and attach screenshots plus a live link. maple imports dev-missing-region-check.csv on dev as e2e.admin@statbus.org (account created on dev by hibiscus for agent checks, password kept outside the repo), shoots the data page and the download at 1440x1000, attaches them and notes the job's URL. Request 2 is resolved when those are on this ticket.
file:shots/01-data-page-row-warning.png (116619 bytes, sha256:ebf378a6) dev rc.05: missing-region warning shown
file:shots/01b-data-page-region-cell-marked.png (113309 bytes, sha256:6d5ea10a) dev rc.05: missing-region warning shown
file:shots/02-warning-expanded.png (116560 bytes, sha256:87d50061) dev rc.05: missing-region warning shown
file:shots/03-excel-download-warnings.png (153384 bytes, sha256:6bfaf5ee) dev rc.05: missing-region warning shown
file:shots/README.md (1078 bytes, sha256:45b62818) dev rc.05: missing-region warning shown
dev rc.05 check (maple): job 29, https://dev.statbus.org/import/jobs/import_job_29/data (left awaiting review). File imported unchanged as Establishments for LU (Job Provided Time), Live frame 2026. Seen: 'Without Region check' Warnings cell reads 'missing', expanded names physical_region_code; its Physical Region cell is marked amber; 'With Region check' row has no warning and no mark. Excel download of warnings has the same row with {"physical_region_code_raw": null}. Matches the expected result. Shots attached (shots).
file:paste-0844.png (12684 bytes, sha256:d1229cf9) pasted from the clipboard in hug tui
file:shots-2/01-missing-region-cell-icon.png (110968 bytes, sha256:0ca6ffe5) Clickable warning icon on master (slot a)
file:shots-2/02-icon-clicked-message.png (111816 bytes, sha256:9f77eb5e) Clickable warning icon on master (slot a)
file:shots-2/03-other-row-no-icon.png (111461 bytes, sha256:a18fe6d7) Clickable warning icon on master (slot a)
file:shots-2/README.md (1293 bytes, sha256:8ffad726) Clickable warning icon on master (slot a)
file:shots-2/a-missing-region-check.csv (248 bytes, sha256:161184e8) Clickable warning icon on master (slot a)
check 5: jhf approved 2026-12-19 (answer to hibiscus's question): dev rc.05 job 29 from dev-missing-region-check.csv, shots/01-03; Warnings 'missing', Physical Region cell marked, other row unmarked, Excel download agrees
check 6: jhf approved 2026-12-19 from shots-2 on master (slot a, afd2491e6): the amber icon on the missing-region cell opens 'missing'; the other row has none. Live on dev follows the next deploy
check 7: jhf approved 2026-12-19: shots/02 shows the expanded Warnings cell 'physical_region_code' over 'missing'; shots-2/02 shows the cell icon's 'missing' alone
Owner 2026-12-19 (answer 3): wait for the next RC; dev keeps taking release candidates only. The icon reaches dev with that RC.
2026-12-21 inventory: dev job 29 (this task's 2-row check) is rejected (e2e.admin, 2026-12-19 19:22); row 1 carries the missing-region warning as intended.
## History
- 2026-12-02T14:16 todo -> doing/active (take)
- 2026-12-02T17:28 doing/active -> doing/waiting (wait)
- 2026-12-18T18:58 request 1 by jhf
- 2026-12-18T18:58 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T18:58 request 1 acknowledged by hibiscus
- 2026-12-18T18:59 request 1 in progress by hibiscus: hug task attach xa7vcn /Users/jhf/ssb/statbus_b/tmp/xa7vcn/dev-missing-region-check.csv
- 2026-12-18T19:00 resolved request 1 by hibiscus
- 2026-12-18T19:08 request 2 by jhf
- 2026-12-18T19:08 request 2 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T19:08 request 2 acknowledged by hibiscus
- 2026-12-18T19:09 request 2 in progress by hibiscus: hug task note xa7vcn "Request 2 (owner, 2026-12-18): do the dev check and attach screenshots plus a live link. maple imports dev-missing-regi…"
- 2026-12-18T19:36 resolved request 2 by hibiscus
- 2026-12-19T08:45 request 3 by jhf
- 2026-12-19T08:45 request 3 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T08:45 request 3 acknowledged by hibiscus
- 2026-12-19T08:45 request 3 in progress by hibiscus: hug task set xa7vcn
- 2026-12-19T08:45 resolved request 3 by hibiscus
- 2026-12-19T08:46 request 4 by jhf
- 2026-12-19T08:46 request 4 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T08:46 request 4 acknowledged by hibiscus
- 2026-12-19T08:46 resolved request 4 by hibiscus
- 2026-12-19T08:46 doing/waiting -> doing/asked (ask); was waiting_asked_by: hibiscus; waiting_on: observing on dev after the next RC (queue item 10); waiting_since: 2026-12-17T16:36
- 2026-12-19T08:51 asked question 2 of jhf, 2 open (doing/asked -> doing/asked)
- 2026-12-19T14:17 request 5 by jhf
- 2026-12-19T14:17 request 5 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T14:17 request 5 acknowledged by hibiscus
- 2026-12-19T14:18 request 5 in progress by hibiscus: hug task set xa7vcn
- 2026-12-19T14:18 resolved request 5 by hibiscus
- 2026-12-19T14:18 asked question 3 of jhf, 3 open (doing/asked -> doing/asked)
- 2026-12-19T14:20 answered asked (question 3), by jhf, for hibiscus (doing/asked -> doing/asked):
  > Approve? This shot is the warning itself: the row's Warnings cell expanded names the column, 'physical_region_code', over 'missing'. The cell's own icon (shots-2/02-icon-clicked-message.png, master) opens 'missing' alone, as it sits on Physical Region. Ticking checks 5-7 closes the task.
  approved
- 2026-12-19T14:20 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T14:20 answer 1 acknowledged by hibiscus
- 2026-12-19T14:20 hibiscus read the answer: hug task check xa7vcn 5 "jhf approved 2026-12-19 (answer to hibiscus's question): dev rc.05 job 29 from dev-missing-region-check.csv, shots/01-0…"
- 2026-12-19T14:21 answered asked (question 2), by jhf, for hibiscus (doing/asked -> doing/asked):
  > The clicked icon on a missing-region cell says only 'missing' (shot 02). It opens on the Physical Region cell, so I think that is clear. Keep it, or say 'Physical region: missing'?
  keep it, approved
- 2026-12-19T14:21 answer 2 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T14:21 answer 2 acknowledged by hibiscus
- 2026-12-19T14:21 answered asked (question 1), by jhf, for hibiscus (doing/asked -> doing/active):
  > Dev takes release candidates, not master: the orchestrator deploys an rc tag there (rung 6), dev runs rc.05 from 2026-12-03, and AGENTS.md says never to deploy master's untagged tip. deploy-to-dev can take a named commit by dispatch, so I can put master (with gwn5mm, the icon) on dev now. Do it, making dev a master canary from now on, or wait for the next RC?
  Wait for the next RC
- 2026-12-19T14:21 answer 3 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T14:21 answer 3 acknowledged by hibiscus
- 2026-12-19T14:21 hibiscus read the answer: hug task note xa7vcn "Owner 2026-12-19 (answer 3): wait for the next RC; dev keeps taking release candidates only. The icon reaches dev with …"
- 2026-12-19T14:21 answer 2 in progress by hibiscus: hug task note xa7vcn "Owner 2026-12-19 (answer 3): wait for the next RC; dev keeps taking release candidates only. The icon reaches dev with …"
- 2026-12-19T14:21 doing/active -> done (done); was doing_since: 2026-12-02T14:16
