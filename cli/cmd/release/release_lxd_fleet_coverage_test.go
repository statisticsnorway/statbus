package releasecmd

// gx3dvj: the LXD fault fleet runs only the scenarios ./sb release
// covered-subset leaves uncovered, and `release stable` accepts such a run
// when every other scenario is covered by a whole-fleet pass at an earlier RC.

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/release"
)

const (
	lxdFaultA = "5-fault-a"
	lxdFaultB = "5-fault-b"
	lxdRC1    = "v2026.08.0-rc.01"
	lxdRC2    = "v2026.08.0-rc.02"
)

// lxdFixture commits three default fault scenarios (arcFixture's
// fixture-default and two more) plus a smoke-only happy
// scenario (outside the LXD domain), tags rc.01, applies change, tags rc.02.
// It returns the repo, the rc.01 commit and the rc.02 commit.
func lxdFixture(t *testing.T, change func(dir string)) (string, string, string) {
	t.Helper()
	dir, _ := arcFixture(t,
		"test/install-recovery/scenarios/0-happy-install.sh",
		"test/install-recovery/scenarios/"+lxdFaultA+".sh",
		"test/install-recovery/scenarios/"+lxdFaultB+".sh",
		"app/page.tsx", "postgres/start.sh",
	)
	writeSensitivePathsFile(t, dir, "postgres/")
	anchor := runGitInCmd(t, dir, "rev-parse", "HEAD")
	runGitInCmd(t, dir, "tag", "-a", lxdRC1, "-m", lxdRC1)
	change(dir)
	runGitInCmd(t, dir, "add", ".")
	runGitInCmd(t, dir, "commit", "-q", "-m", "change")
	target := runGitInCmd(t, dir, "rev-parse", "HEAD")
	runGitInCmd(t, dir, "tag", "-a", lxdRC2, "-m", lxdRC2)
	addOriginRemote(t, dir)
	pushTags(t, dir)
	return dir, anchor, target
}

func rewrite(t *testing.T, dir, path string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, path), []byte("changed\n"), 0o644); err != nil {
		t.Fatal(err)
	}
}

// stubLXDRuns answers LXD evidence from successful lxd-fleet run titles per
// commit, read through the production title predicate.
func stubLXDRuns(t *testing.T, titles map[string][]string) {
	t.Helper()
	old := lxdScenarioEvidence
	lxdScenarioEvidence = func(target string, scenario release.Scenario) release.EvidenceAt {
		return func(commit string) (bool, string, error) {
			for i, title := range titles[commit] {
				if release.LXDTitleProves(title, scenario.Name, commit == target) {
					return true, "run " + string(rune('1'+i)) + " " + title, nil
				}
			}
			return false, "", nil
		}
	}
	t.Cleanup(func() { lxdScenarioEvidence = old })
}

func lxdUncovered(t *testing.T, dir, target string) ([]string, []workflowCoverageResult) {
	t.Helper()
	results, err := decideWorkflowCoverage(dir, release.WorkflowLXD, target)
	if err != nil {
		t.Fatal(err)
	}
	for _, r := range results {
		if r.Err != nil {
			t.Fatalf("%s undecidable: %v", r.Scenario.Name, r.Err)
		}
	}
	return uncoveredScenarioNames(results), results
}

const wholeTitle = "LXD fault fleet " + lxdRC1 + ": all scenarios"

func TestLXDCoveredSubset_AppOnlyChangeDispatchesNothingAndNamesTheCoveringRun(t *testing.T) {
	dir, anchor, target := lxdFixture(t, func(dir string) { rewrite(t, dir, "app/page.tsx") })
	stubLXDRuns(t, map[string][]string{anchor: {wholeTitle}})

	uncovered, results := lxdUncovered(t, dir, target)
	if len(uncovered) != 0 {
		t.Fatalf("app-only change must leave no fault scenario to run, got %v", uncovered)
	}
	if len(results) != 3 {
		t.Fatalf("LXD domain is the three default fault scenarios (0-happy-* belongs to smoke), got %d", len(results))
	}
	for _, r := range results {
		detail := coveredSubsetDetail(r)
		if !strings.Contains(detail, "covered by "+lxdRC1) || !strings.Contains(detail, wholeTitle) {
			t.Fatalf("summary must name the covering whole-fleet run per scenario: %s", detail)
		}
	}
}

func TestLXDCoveredSubset_PayloadChangeDispatchesEveryScenario(t *testing.T) {
	dir, anchor, target := lxdFixture(t, func(dir string) { rewrite(t, dir, "postgres/start.sh") })
	stubLXDRuns(t, map[string][]string{anchor: {wholeTitle}})
	uncovered, _ := lxdUncovered(t, dir, target)
	if strings.Join(uncovered, " ") != lxdFaultA+" "+lxdFaultB+" fixture-default" {
		t.Fatalf("postgres/ change must dispatch every fault scenario, got %v", uncovered)
	}
}

func TestLXDCoveredSubset_OwnScenarioChangeDispatchesOnlyThatScenario(t *testing.T) {
	dir, anchor, target := lxdFixture(t, func(dir string) {
		rewrite(t, dir, "test/install-recovery/scenarios/"+lxdFaultB+".sh")
	})
	stubLXDRuns(t, map[string][]string{anchor: {wholeTitle}})
	uncovered, _ := lxdUncovered(t, dir, target)
	if strings.Join(uncovered, " ") != lxdFaultB {
		t.Fatalf("got %v, want only %s", uncovered, lxdFaultB)
	}
}

func TestLXDCoveredSubset_SubsetRunAtAnEarlierRCCoversNothing(t *testing.T) {
	dir, anchor, target := lxdFixture(t, func(dir string) { rewrite(t, dir, "app/page.tsx") })
	stubLXDRuns(t, map[string][]string{anchor: {"LXD fault fleet " + lxdRC1 + ": scenarios " + lxdFaultA}})
	uncovered, _ := lxdUncovered(t, dir, target)
	if strings.Join(uncovered, " ") != lxdFaultA+" "+lxdFaultB+" fixture-default" {
		t.Fatalf("only a whole-fleet pass may cover a later RC, got uncovered %v", uncovered)
	}
}

func greenLXDAt(t *testing.T, target string) {
	t.Helper()
	stubWorkflowSeams(t, func(workflow, sha string) release.WorkflowCheckResult {
		if workflow == release.WorkflowLXDFleet && sha == target {
			return release.WorkflowCheckResult{Status: release.WorkflowCheckGreen, RunURL: "https://example.invalid/run/2", RunID: 2}
		}
		return release.WorkflowCheckResult{Status: release.WorkflowCheckMissing}
	}, trivialComplete)
}

func TestLXDStableGate_AcceptsCoveredOnlyRunNamingTheCoveringRC(t *testing.T) {
	dir, anchor, target := lxdFixture(t, func(dir string) { rewrite(t, dir, "app/page.tsx") })
	greenLXDAt(t, target)
	stubLXDRuns(t, map[string][]string{
		anchor: {wholeTitle},
		target: {"LXD fault fleet " + lxdRC2 + ": scenarios none"},
	})
	var verdict gateVerdict
	out := captureStdout(t, func() { verdict = checkInstallRecoveryHarnessGate(dir, lxdRC2, target, target[:7]) })
	if verdict != gatePassed {
		t.Fatalf("covered-only run must promote; output:\n%s", out)
	}
	for _, s := range []string{lxdFaultA, lxdFaultB, "fixture-default"} {
		if !strings.Contains(out, s+": covered by "+lxdRC1) {
			t.Fatalf("gate must state %s is covered by %s; output:\n%s", s, lxdRC1, out)
		}
	}
}

func TestLXDStableGate_AcceptsSubsetRunPlusCoverage(t *testing.T) {
	dir, anchor, target := lxdFixture(t, func(dir string) {
		rewrite(t, dir, "test/install-recovery/scenarios/"+lxdFaultB+".sh")
	})
	greenLXDAt(t, target)
	stubLXDRuns(t, map[string][]string{
		anchor: {wholeTitle},
		target: {"LXD fault fleet " + lxdRC2 + ": scenarios " + lxdFaultB},
	})
	var verdict gateVerdict
	out := captureStdout(t, func() { verdict = checkInstallRecoveryHarnessGate(dir, lxdRC2, target, target[:7]) })
	if verdict != gatePassed || !strings.Contains(out, "1 at this commit, 2 inherited") {
		t.Fatalf("subset run plus coverage must promote; output:\n%s", out)
	}
}

func TestLXDStableGate_RefusesScenarioWithNeitherPassNorCoverage(t *testing.T) {
	dir, anchor, target := lxdFixture(t, func(dir string) { rewrite(t, dir, "postgres/start.sh") })
	greenLXDAt(t, target)
	stubLXDRuns(t, map[string][]string{
		anchor: {wholeTitle},
		target: {"LXD fault fleet " + lxdRC2 + ": scenarios " + lxdFaultA},
	})
	var verdict gateVerdict
	out := captureStdout(t, func() { verdict = checkInstallRecoveryHarnessGate(dir, lxdRC2, target, target[:7]) })
	if verdict == gatePassed || !strings.Contains(out, "1/3 scenarios have passed") {
		t.Fatalf("%s neither ran nor is covered: the gate must refuse; output:\n%s", lxdFaultB, out)
	}
}
