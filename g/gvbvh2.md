---
id: gvbvh2
title: "A stopped import is a cancelled import"
state: "done"
type: feature
priority: ""
assignee: ["iwazaru"]
labels: []
group: ""
rank: "zzzzzzzzzzz4"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-03T11:32"
---

## Goal
Stop on an import becomes Cancel: final, the job reads Cancelled, links to its data, clears the Import indicator, and is redone by Clone.

## Purpose
Owner review of rc.04 (job 18 on dev): after stopping, the Import button kept its yellow 'work running' indicator, the job list row has no link to its data page, and 'Stopped' suggests a Start that does not exist.

## Principle
Name what it is: an import ended by a person is cancelled, not paused; Clone is the way to run it again. The indicator reflects actual running work. Every finished job, cancelled included, links to its data page. Rename consistently in UI and messages; the stored state value may stay if renaming it costs a risky migration, but its COMMENT ON says cancelled.

## Details
Dev job 18 (Clone of job #17), 'Stopped by jorgen, 0 rows imported'. Indicator: Import button outline + ⓘ in the nav (app). Job list row: app/src/app/import/jobs/page.tsx; job page: app/src/app/import/jobs/[jobSlug]/data; stop code app/src/app/import/jobs/stop-job.ts. Release notes call it 'Stop a running import'.

## Depends on

## Acceptance
- [x] After cancelling a running import, the Import button's running indicator clears within the page's normal refresh, without reload
- [x] The job list row of a cancelled job links to its data page, as finished jobs do
- [x] UI and messages say Cancel / Cancelled by <name>, <n> rows imported; no Stop or Start wording remains; Clone is offered; checked in Chromium and Firefox (screenshots)

## Notes


check 1: cce68e731: import_job_stop calls worker.notify_is_importing_stop. Repro on master: nav Import still border-yellow 15s after stop (tmp/gvbvh2-repro-list-chromium.png, tmp/journal.md). After: e2e import-job-cancel asserts data-nav-running=false without reload, Chromium+Firefox pass (tmp/gvbvh2-e2e.log); SQL 455.1b hears {is_importing:false}; tmp/gvbvh2-notify-check.sql gives 0 notifications before, 1 after.
check 2: Status badge links to /import/jobs/<slug>/data for every state but waiting_for_upload; Analysis column shows cancelled jobs' counts with link. e2e asserts the 'Cancelled' link and navigates through it (both browsers).
check 3: Menu 'Cancel', page 'Cancel import', confirm says final + clone, badge 'Cancelled', 'Cancelled by E2E Admin, 8 000 rows imported. To run it again, clone it.' + Clone… button opening palette Clone items; SQL errors reworded. Screenshots tmp/gvbvh2-{list,page,clone}-{chromium,firefox}.png in ~/ssb/statbus_g, read and checked.
landed cce68e7 on master 2026-12-03: import: Stop becomes Cancel; cancelling clears the Import indicator, the job…
Shipped in cce68e731 (master). Release notes for next RC: rename 'Stop a running import' to 'Cancel a running import'; cancelled jobs are rerun via Clone. Local-only helper app/playwright.gvbvh2.config.ts (uncommitted) runs specs in Chromium+Firefox on slot g.
Reflection (open, 2026-12-03, iwazaru): nothing misled me; gap: a copied .env.config keeps POSTGRES_APP_DB/USER and SITE_DOMAIN of the source slot, which broke rest and sign-in until changed to statbus_g and g.localhost
## History
- 2026-12-03T11:07 todo -> doing/active (take)
- 2026-12-03T11:32 doing/active -> doing/review (review: iwazaru ticked the last own check)
- 2026-12-03T11:32 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-03T11:32 doing/review -> done (done); was doing_since: 2026-12-03T11:07; review_by: rabbit; review_since: 2026-12-03T11:32
