---
id: z06znz
title: "Tests 401, 402, 406, 412 have stale expected output on master"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzvv"
created: 2026-11-30
updated: 2026-11-30
model: "claude-opus-5-5"
branch: "review/afs5jm-download-columns"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-02T00:00"
done_release: "v2026.12.0"
---

## Goal
Tests 401, 402, 406 and 412 pass on master, each changed hunk explained by a known cause.

## Purpose
CI's fast tests skip 4xx, so these drifted unseen; a 4xx run can only show a regression once they are green.

## Principle
Diagnose every hunk; bless only what a known change explains; fix any real regression.

## Details
Seen 2026-11-30 00:05 by rabbit (tmp/dbmsxy-one-merge/test-4xx.log), diagnosed 03:15 (tmp/journal.md). 406: test defect, both category picks were id 1 (path A in two standards); fixed in 9c8116746, written-not-refused asserted. 412: stat_definition gained lu_es_rollup (d2e4a9597); expected re-blessed in 9c8116746. 402: the BRREG history sample has birth dates later than its history years, refused since f2gx3m; the jobs then wait for review (review NULL with errors). With review=false about half the ES rows are refused. 401: timing class (OK to SLOW) and analytics task count (114 to 100) are machine and batching dependent; bless with 402.

## Depends on

- 98gg49
## Acceptance
- [x] ./dev.sh test 401 402 406 412 all ok on master, with a note mapping each changed hunk to its cause
- [x] 406: whether a regular user's partial-period edit of another user's activity is refused or written, decided and asserted
- [x] [Owner] jhf decides 402's sample: bless the refusals or align the sample's birth dates to the history years; answer recorded in Notes, then done that way

## Questions
- 2026-11-30T04:15 question 1 by rabbit to jhf:
  The Norway history sample (test 402) has birth dates later than its history years, so since the later-year rule about half its rows are refused. Should I bless the test with those refusals, or change the sample's birth dates to fit the years (as was done for the demo rows)? I recommend changing the sample.
  answered 2026-12-01T14:11 by jhf:
    Owner in chat 2026-12-01 14:11 (recorded by rabbit): change the sample so its birth dates fit its history years; nothing else should change, since everything respects birth date and validation is just stricter. A test must still verify the rule refuses a row born in a later year than its valid_from.

## Notes


03:15 rabbit, diagnosed all four on master (template from master, branch migrations rolled back).
406: test defect, not product. cat_a/cat_b were the first two enabled categories by path across both installed standards, and both have a path 'A' (ids 1 and 1814), so the partial 'change' set category 1 to 1 and sql_saga merged the rows (tmp/z06znz-406-probe-testdb.out). On the Norway copy, a regular user's partial edit splits as expected (tmp/z06znz-406-probe.log). Fixed: pick from public.activity_category_enabled (the installation's standard, as the edit form offers); the data output matches the expected again.
412: stat_definition gained lu_es_rollup (default sum); the refusal's 'Failing row contains (...)' lists the new column. Same refusal.
401: timing class ES processing OK to SLOW, and 100 analytics tasks instead of 114. Both are machine and derive-batching dependent; noted, not a product change.
402: the BRREG history sample has birth dates later than its history years. Since f2gx3m (later-year birth date refused, owner 2026-11-26 23:58) 288 of 1000 LU 2015 rows are refused, the jobs stopped at waiting_for_review (review NULL with errors), and the rest of the test ran on unprocessed jobs. With review=false (as 401) they finish, but about half the ES rows go (later-year birth, or their LU refused). Asked the owner: bless the refusals, or align the sample's birth dates.
check 2: 406 decided as written, not refused: a regular user's partial edit of the admin's activity splits into 2024 admin / 2025 regular / 2026- admin, asserted by 406 (green, 91b...); the earlier 1-row output was a test defect (both category picks id 1, duplicate path A across two standards).
landed 9c81167 on master 2026-11-30: test: 406 changes the activity between two categories of the installation's…
Correction to check 2's evidence: the commit is 9c8116746 (not '91b...'). 406 and 412 green on master's template. Remaining for check 1: 402 waits on the owner's answer (question 1); 401's two differences (timing class, analytics task count) are bless-only and go with 402.
03:35 CI green for 9c8116746 (Fast Tests @ exercised-sha=9c8116746 success; app build & lint, Go Test, Images, Harness Selftest success). 406 and 412 done. 402 and 401 wait on the owner's check.
7a2e2325b on master: history sample birth dates fit their years (files + generator create.sql); 402 blessed with every history job finished, other hunks mapped to causes in the commit message (reset report e15dec6b0/d2e4a9597, policy 6244337c7, analytics count). 401 NOT blessed: ES processing 811.67 s vs 53.65 s (29.6 vs 447.8 rows/s) is a real regression, filed 98gg49; my 2026-11-30 note calling it machine-dependent was wrong.
check 3: Owner answered 14:11 (change the sample); done in 7a2e2325b
landed 7a2e232 on master 2026-12-01: samples, test: the Norway history sample's birth dates fit its years; 402 loads…
CI green for 7a2e2325b (Fast Tests @ exercised-sha=7a2e2325b success; app build & lint, Notify cloud services success).
19:49 401 green on review/import-columns 6c02a5ac8 (fix 98gg49 a6f525e4e). Hunks: review false->'never' (1zpg7g); import tasks 105->99 (dbmsxy checks 5-6: each job skips tags); analytics 114->100 (master's own since 11-09, confirmed on master schema tmp/98gg49/401-master.out). 402 green on master (7a2e2325b). Check 1 ticks once the branch lands on master and 401 402 406 412 pass there.
shipped in v2026.12.0 (9c81167)
handed on after v2026.12.0: check 1 open, rabbit's active work
landed 9974cb8 on master 2026-12-01: test: 401 passes again at its benchmark speed; ES processing 55.8 s (98gg49…
check 1: On master 96c1526f7 (2026-12-02 00:00): ./dev.sh test 401 402 406 412 all ok (tmp/land/z06znz.log; 401 114 s, 402 27 s). Changed hunks: 401 98gg49 (ES processing 812 s -> 55.8 s, a6f525e4e, now migration 20261201231007) and the tags step skipped (105->99 import tasks); 401 echo of master's named \copy column list; 402 eight brreg_*_2024 jobs skip the tags step their files lack (400->376 import_job_process tasks, 408->384 import tasks; probe tmp/land/402-skip.sql); 406 and 412 unchanged.
shipped in v2026.12.1 (9974cb8)
## History
- 2026-11-30T03:54 todo -> doing/active (take with afs5jm)
- 2026-11-30T04:15 doing/active -> doing/asked (ask)
- 2026-12-01T14:11 answered asked, by jhf, for rabbit (doing/asked -> doing/active):
  > The Norway history sample (test 402) has birth dates later than its history years, so since the later-year rule about half its rows are refused. Should I bless the test with those refusals, or change the sample's birth dates to fit the years (as was done for the demo rows)? I recommend changing the sample.
  Owner in chat 2026-12-01 14:11 (recorded by rabbit): change the sample so its birth dates fit its history years; nothing else should change, since everything respects birth date and validation is just stricter. A test must still verify the rule refuses a row born in a later year than its valid_from.
- 2026-12-01T14:11 answer 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-01T14:11 answer 1 acknowledged by rabbit
- 2026-12-01T14:54 rabbit read the answer: hug task note z06znz "7a2e2325b on master: history sample birth dates fit their years (files + generator create.sql); 402 blessed with every …"
- 2026-12-01T23:58 doing/depends -> doing/active (dependency 98gg49)
- 2026-12-02T00:00 doing/active -> done (done after rabbit ticked check 1 (release v2026.12.0)); was doing_since: 2026-11-30T03:54; doing_with: afs5jm
