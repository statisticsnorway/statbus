---
id: "jz84kz"
title: "Keep a failed upgrade visible until a newer upgrade is scheduled"
state: "doing"
assignee: ["hibiscus"]
updated_date: '2026-10-20 20:45'
labels: ["upgrade","release-check","next-release"]
rank: "00000000001l"
dependencies: []
priority: high
type: "feature"
origin: "backlog:STATBUS-435"
aliases: ["STATBUS-435"]
backlog_type: "spike"
created: "2026-09-29 21:23"
updated: "2026-10-20 20:45"
stage: "asked"
doing_since: "2026-12-23T16:07"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
held_by: ["hibiscus"]
asked_what: "**Land it?** jz84kz: a failed upgrade must stay failed when an older release is already installed.\n\nThe paid run you gave me the machine for is green. In both arcs, an installed stable release (94e55083) stood beside a newer upgrade that had failed (for example 1c541fa5), and the failed one stayed 'failed'. That is your 2026-10-01 rule.\n\nOnly tests change: 5 files, 97 lines added, no product code. Branch jz84kz-arcs-assert-rule at 94e55083c.\n- **A. Merge it to master now** and close the ticket once master CI is green.\n- **B. Hold it:** say what to change first.\n\nI recommend A."
asked_for: "jhf"
asked_since: "2026-12-23T16:41"
asked_by: "hibiscus"
---

## Goal
Prove that an older installed release cannot hide a newer failed upgrade.

## Purpose
Operators must still see an upgrade failure until a newer upgrade is scheduled to replace it.

## Principle
Compare versions, not release labels. Keep superseded attempts in history. Tests set release metadata explicitly.

## Details
Simple example (A is oldest, C is newest):
1. A is installed and working. It is a stable release.
2. We try newer B. B fails and the machine returns to A.
3. B must still say 'failed'. A being stable does not hide B's failure, even if B is an untagged commit.
4. Later, we schedule newer C. B can now say 'superseded', meaning replaced by a newer scheduled upgrade. B stays in history. C does not need to finish installing first.

Agreed rule: compare versions, not stable/RC/commit labels. Supersede when a strictly newer upgrade is scheduled. This is the owner's final decision of 2026-10-01 13:24 UTC, replacing the earlier suggestion to wait for successful installation.

Already implemented: the database rule is on master in migration 20261001163000, covered by SQL test 130_statbus_435_version_first_upgrade_supersession.sql.

Remaining change: only tests, on jz84kz-arcs-assert-rule at 94e55083c. Both end-to-end tests explicitly mark installed A as stable before trying B, then check that newer failed B stays failed. They do not rely on GitHub discovering the release label.

Evidence on that commit: PG Tests 51426173091, Test Smoke 51429671875, and both arcs in Upgrade Arc Harness 51430870570 passed. The local regression test fails under the replaced database rule and passes under the current rule. Earlier launches 51426098177 and 51427667441 failed on missing prerequisites and prove nothing about correctness.

Historical limit: discovery output was not captured for the two original September tests. We cannot claim what GitHub discovery returned there. The new tests set the metadata explicitly.

Status: test branch not merged. Awaiting your landing approval in question 3, then master CI before closing.
## Simple example
A, B and C are versions in order from oldest to newest.

1. A is installed and working. It is labelled a stable release.
2. We try upgrading to newer B. B fails, and the machine returns to A.
3. B must still say 'failed'. A being stable does not make B's failure go away, even if B is only an untagged commit.
4. Later, we schedule still newer C. B may now say 'superseded': C replaces it as the upgrade to try. B stays in history. C does not have to finish installing first.

Here, 'superseded' means replaced by a newer scheduled upgrade, not successfully installed or deleted.

## Agreed rule
Owner's final decision, 2026-10-01 13:24 UTC: supersede at scheduling time, but only with a strictly newer version. Compare version keys, then commit dates where applicable. The stable/RC/commit label is metadata, not a ranking. This final decision replaces the earlier suggestion to wait for a successful installation.

## What is implemented
The database rule is already on master: migration 20261001163000_statbus_435_version_first_upgrade_supersession, covered by SQL test 130_statbus_435_version_first_upgrade_supersession.sql.

The remaining branch changes only tests: jz84kz-arcs-assert-rule, commit 94e55083c, five files, 97 added lines. The rollback-pair-terminal and restore-broke-reattempt end-to-end tests explicitly record installed A as a stable release before scheduling B. After B fails, they check that A is still an installed release and newer B is still failed. This makes the test independent of whether GitHub discovers A's release label.

## Evidence
On commit 94e55083c:
- PG Tests 51426173091 passed, including the new installed-release supersession self-test.
- Test Smoke 51429671875 passed.
- Upgrade Arc Harness 51430870570 passed both end-to-end tests. Both logs confirm that newer B stays failed beside installed stable A.
- The local regression test was red under the replaced database rule and green under the current rule.

Earlier launches 51426098177 and 51427667441 failed on missing prerequisites, not on this rule. They are not evidence of correctness.

## Historical evidence limit
The original September run showed older stable A superseding newer failed B. Failed GitHub tag fetches were seen elsewhere in that fleet run, but discovery output was not captured for these two tests. We cannot claim what discovery returned there. The new tests remove that uncertainty by setting A's metadata explicitly.

## Landing
The test branch has not been merged. Owner approval is required before merging. After approval: merge, inspect master CI, then close the ticket.

## Acceptance
- [x] #1 Owner decision recorded (2026-10-01 13:24 UTC): supersede at schedule time, strictly newer version across tiers, release_status never ranks, failed rows superseded only by a newer scheduled candidate, rows retained
- [x] #2 upgrade_supersede_older drops the tier term and orders purely by (version key, committed_at); forward migration only (shipped SQL); pg_regress covers installed-release-A vs newer-failed-RC-B (B survives), newer-C-scheduled supersedes failed B, and equal-version ordering
- [x] #3 The two arcs control or assert the discovery/enrichment outcome and give the intended verdict independently of live GitHub discovery success; record the limits of the existing Hetzner comparison evidence; assertions match the ruling (failed survives when nothing newer is scheduled)

## Implementation Notes

- Added forward migration `20261001163000_statbus_435_version_first_upgrade_supersession`: `upgrade_supersede_older` no longer reads or compares `release_status`. Parseable versions compare by `(upgrade_version_key(commit_version), committed_at)` across all statuses; if either side is unversioned, the comparison falls back to `committed_at`.
- Added focused pg_regress coverage for the observed older installed A/newer failed B shape, newer scheduled C superseding B, equal-version tie-breaking, and both mixed-version-key fallback directions. Updated the existing procedure regression to assert version-first behavior across statuses.
- Verified `rollback-pair-terminal-arc.sh` and `restore-broke-reattempt-arc.sh` already assert `failed` after sequences where no newer candidate is scheduled. No arc changes were needed.


## Questions
- 2026-12-21T17:48 question 1 by hibiscus to jhf (check 3):
  **Next release?** jz84kz: when an installed release may supersede a newer failed upgrade.
  
  I found check 2 already done on master (migration 20261001163000, pg_regress test 130) and ticked it. Only check 3 is open: the two LXD arcs, rollback-pair-terminal and restore-broke-reattempt, assert your 2026-10-01 rule without depending on live GitHub discovery.
  - **A. Yes, tag next-release:** edit the two arcs' assertions and prove them in one arc run on the candidate. The run is paid, so it waits until you are back.
  - **B. Wait:** the rule is enforced and tested in SQL already; only the arcs' assertions lag.
  
  I recommend B. The product behaviour is done, and what is left needs a paid run.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 2 by hibiscus to jhf (check 3):
  **Next release?** jz84kz: when an installed release may supersede a newer failed upgrade.
  
  I found check 2 already done on master (migration 20261001163000, pg_regress test 130) and ticked it. Only check 3 is open: the two LXD arcs, rollback-pair-terminal and restore-broke-reattempt, assert your 2026-10-01 rule without depending on live GitHub discovery.
  - **A. Yes, tag next-release:** edit the two arcs' assertions and prove them in one arc run on the candidate. The run is paid, so it waits until you are back.
  - **B. Wait:** the rule is enforced and tested in SQL already; only the arcs' assertions lag.
  
  I recommend B. The product behaviour is done, and what is left needs a paid run.
  answered 2026-12-23T16:00 by jhf:
    A - let's do the paid run,  you have the machine now and for an hour or two.
- 2026-12-23T16:41 question 3 by hibiscus to jhf (place 2026-12-22T18:18:59Z jz84kz#3):
  **Land it?** jz84kz: a failed upgrade must stay failed when an older release is already installed.
  
  The paid run you gave me the machine for is green. In both arcs, an installed stable release (94e55083) stood beside a newer upgrade that had failed (for example 1c541fa5), and the failed one stayed 'failed'. That is your 2026-10-01 rule.
  
  Only tests change: 5 files, 97 lines added, no product code. Branch jz84kz-arcs-assert-rule at 94e55083c.
  - **A. Merge it to master now** and close the ticket once master CI is green.
  - **B. Hold it:** say what to change first.
  
  I recommend A.

## Notes
check 2: Done on master by 20261001163000_statbus_435_version_first_upgrade_supersession (upgrade_supersede_older orders by (version key, committed_at); release_status no longer ranks) with pg_regress test/sql/130_statbus_435_version_first_upgrade_supersession.sql; found by hibiscus 2026-12-21 triage


Owner 2026-12-23 20:00: A, goes into the next release, and a paid arc run now (he gave the machine for an hour or two). Branch jz84kz-arcs-assert-rule at 94e55083c: both arcs record the installed A as a stable release (the outcome discovery gives when A has a stable tag) before scheduling, then assert the newer failed upgrade is still 'failed' after the installer applied upgrade_supersede_older. So the verdict no longer depends on GitHub discovery. New test arc-installed-release-supersession-test.sh runs the two helpers on real rows: green now, red under the replaced rule (down migration of 20261001163000), log tmp/test-jz84kz.log in statbus_test. Arc run 51426098177 (base be8bd1731, the two arcs). Limit of the Hetzner comparison evidence: the 21 failed tag fetches were in eight jobs, but the two disputed arcs had no discovery output, so A being 'commit' there was inferred, not seen.
Correction: arc run 51426098177 proved nothing. It stopped in discovery, before any machine started, because a commit run must name the version it upgrades from. Images are being built for 94e55083c, then the two arcs are dispatched with from=v2026.12.1 and base = the commit itself. cli/cmd and internal/release Go tests and the arc self-tests pass locally. PG Tests on the branch: 51426173091.
Arc run 51427667441 also proved nothing: both arcs were refused in their first minute, before forking a machine, because arcs start from the installed checkpoint that a Test Smoke run (0-happy-install) leaves for the same commit, and 94e55083c had none. Now running Test Smoke 51429671875 with from=v2026.12.1, then the two arcs again.
PG Tests 51426173091 passed on 94e55083c.
check 3: Arc run 51430870570 on 94e55083c: rollback-pair-terminal and restore-broke-reattempt both PASS. Each recorded the installed A (94e55083) as a stable release, then found the newer failed upgrade (1c541fa5, b5b76c2c) still 'failed'. So the verdict does not depend on live GitHub discovery. Test Smoke 51429671875 and PG Tests 51426173091 (with the new self-test) passed on the same commit.
check 3: 94e55083c: both arcs explicitly record installed A as stable, then assert newer failed B remains failed. Both passed in 51430870570. PG Tests 51426173091 and Smoke 51429671875 passed. Historical discovery evidence limits are stated in Details.
## History
- 2026-12-21T17:48 todo -> todo/design (ask)
- 2026-12-22T14:19 answered design (check 3), by hibiscus, for hibiscus (todo/design -> todo/ready):
  > **Next release?** jz84kz: when an installed release may supersede a newer failed upgrade.
  >
  > I found check 2 already done on master (migration 20261001163000, pg_regress test 130) and ticked it. Only check 3 is open: the two LXD arcs, rollback-pair-terminal and restore-broke-reattempt, assert your 2026-10-01 rule without depending on live GitHub discovery.
  > - **A. Yes, tag next-release:** edit the two arcs' assertions and prove them in one arc run on the candidate. The run is paid, so it waits until you are back.
  > - **B. Wait:** the rule is enforced and tested in SQL already; only the arcs' assertions lag.
  >
  > I recommend B. The product behaviour is done, and what is left needs a paid run.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 todo/ready -> todo/design (ask)
- 2026-12-23T16:00 answered design (question 2, check 3), by jhf, for hibiscus (todo/design -> todo/ready):
  > **Next release?** jz84kz: when an installed release may supersede a newer failed upgrade.
  >
  > I found check 2 already done on master (migration 20261001163000, pg_regress test 130) and ticked it. Only check 3 is open: the two LXD arcs, rollback-pair-terminal and restore-broke-reattempt, assert your 2026-10-01 rule without depending on live GitHub discovery.
  > - **A. Yes, tag next-release:** edit the two arcs' assertions and prove them in one arc run on the candidate. The run is paid, so it waits until you are back.
  > - **B. Wait:** the rule is enforced and tested in SQL already; only the arcs' assertions lag.
  >
  > I recommend B. The product behaviour is done, and what is left needs a paid run.
  A - let's do the paid run,  you have the machine now and for an hour or two.
- 2026-12-23T16:00 answer 2 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-23T16:00 answer 2 acknowledged by hibiscus
- 2026-12-23T16:00 hibiscus read the answer: hug task set jz84kz
- 2026-12-23T16:07 todo/ready -> doing/active (take)
- 2026-12-23T16:41 doing/active -> doing/asked (ask)
- 2026-12-23T16:41 moved question 3 for jhf to the top
