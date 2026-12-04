---
id: gx3dvj
title: "Fault fleet runs only scenarios whose inputs changed since a passing RC"
state: "done"
type: feature
priority: ""
assignee: ["chipmunk"]
labels: []
group: ""
rank: "zzzzzzzzzzya"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "fleet-subset"
worktree: "/Users/jhf/ssb/statbus_k"
done_at: "2026-12-04T19:26"
---

## Goal
The release orchestrator dispatches only uncovered LXD fault scenarios, as smoke and arcs already do with release covered-subset.

## Purpose
A visual-only RC still runs all 29 fault scenarios (about 40 minutes). 1b7d8f23f (2026-09-04) made the fleet dispatch only uncovered scenarios; 06d2395c2 (2026-09-28, LXD fault gate) removed that decision step from release-fleet-orchestrator.yaml, so the fleet has always run in full since. Smoke and arcs kept their coverage step.

## Principle
One coverage authority: ./sb release covered-subset decides per scenario from prior passing RC evidence and each scenario's input paths; undecidable means the full suite, never a guessed skip. Evidence for a covered fault scenario is a successful whole LXD fleet run at an earlier RC whose scenario inputs are unchanged. Promotion still requires a successful LXD workflow at the RC commit, which a run of only the uncovered scenarios (or none) satisfies by stating what was covered by which earlier run.

## Details
Restore the 'Decision point: which scenarios are uncovered?' step for lxd-fleet.yaml (removed in 06d2395c2, see git show 06d2395c2 -- .github/workflows/release-fleet-orchestrator.yaml), with lxd-fleet.yaml accepting a scenarios input. Check cli/cmd/release/release_coverage_authority.go and cli/internal/release/workflow_check.go (WorkflowLXDFleet) for how promotion reads a partial fleet. Owner question 2026-12-03 08:55 found the regression.

## Depends on

## Acceptance
- [x] An RC whose only change since the previous passing RC is under app/ dispatches no fault scenario (or only those whose inputs include app/), and the run summary names the covering earlier run per scenario
- [x] An RC that changes postgres/ or cli/ dispatches the scenarios whose inputs include those paths
- [x] release stable on such an RC accepts the partial fleet with its covered evidence and refuses when a scenario has neither a pass nor coverage

## Notes


chipmunk: coordinator withdrew this lane before any change; read 06d2395c2 (removed lxd coverage step), no edits made. Released.
Reproduction (tmp/journal.md): every rc lxd-fleet run is titled 'LXD Fork Fleet' with no scenarios input, so each RC runs the whole fleet. The rc.05 run 47116609672 ran all fork scenarios 13:32-14:00 after rc.04 passed (run 47036490272), but rc.04..rc.05 changed cli/, postgres/, migrations/ and test/install-recovery/lib, so all were genuinely uncovered. Every RC pair from 11.1-rc.19 to 12.2-rc.05 touched migrations or lib/lxd-backend.sh. The saving applies to app- and doc-only RCs, which today still run all 29.
7f27c23bd: lxd-fleet.yaml now takes a scenarios input and its run-name states the scope. The orchestrator runs ./sb release covered-subset lxd-fleet.yaml and dispatches the uncovered scenarios, or none, or the whole fleet when coverage is undecidable. release stable needs an lxd-fleet run that passed at the RC and then the per-scenario coverage authority. Red: origin/master covered-subset lxd-fleet.yaml refuses (exit 64, tmp/gx3dvj-red.log). Green: go test ./... passes, ./dev.sh test-harness passes. Real repo: at rc.05 all scenarios are proven by run 47116609672; at 7f27c23bd all 31 are TO RUN, blocked by lxd-fleet.yaml (this commit). The next RC therefore runs the whole fleet, and the RC after it is the first that can skip. Live proof comes from the RC ladder; I did not dispatch the fleet.
check 1: TestLXDCoveredSubset_AppOnlyChangeDispatchesNothingAndNamesTheCoveringRun: an app/-only change leaves 0 uncovered, and each detail names the covering RC and its whole-fleet run. TestLXDCoveredSubset_SubsetRunAtAnEarlierRCCoversNothing. Live proof is due at the second RC after 7f27c23bd
check 2: TestLXDCoveredSubset_PayloadChangeDispatchesEveryScenario (postgres/ change: all) and OwnScenarioChange (only that one); real repo at 7f27c23bd: 31 TO RUN, blocked by changed lxd-fleet.yaml
check 3: TestLXDStableGate_AcceptsCoveredOnlyRunNamingTheCoveringRC, AcceptsSubsetRunPlusCoverage ('1 at this commit, 2 inherited'), RefusesScenarioWithNeitherPassNorCoverage ('1/3 scenarios have passed')
landed 7f27c23 on master 2026-12-04: release: LXD fault fleet runs only scenarios covered-subset leaves uncovered…
Reflection (open, 2026-12-04, chipmunk): The brief's premise ('rc.05 ran all 29 although covered') was false: rc.04..rc.05 changed cli/postgres/migrations. 'Reproduce first' caught it; the instructions held.
## History
- 2026-12-04T18:41 todo -> doing/active (take)
- 2026-12-04T19:00 doing/active -> doing/review (review: chipmunk ticked the last own check)
- 2026-12-04T19:00 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-04T19:26 doing/review -> done (done); was doing_since: 2026-12-04T18:41; review_by: rabbit; review_since: 2026-12-04T19:00
