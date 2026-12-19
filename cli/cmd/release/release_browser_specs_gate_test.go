package releasecmd

import (
	"os"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/release"
)

// w3ypj2: stable promotion reads Browser Specs at the RC commit; only a green run passes.
func TestStableRequiresBrowserSpecsGreen_w3ypj2(t *testing.T) {
	src, err := os.ReadFile(thisRepoFile(t, "cli/cmd/release/release.go"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(src), `checkStableWorkflowGate(release.WorkflowBrowserSpecs, "browser-specs", "SKIP_BROWSER_SPECS", latestRC, rcCommit, rcShort)`) {
		t.Fatal("release stable does not gate on WorkflowBrowserSpecs at the RC commit")
	}
	commit := strings.Repeat("ab", 20)
	for status, want := range map[release.WorkflowCheckStatus]gateVerdict{
		release.WorkflowCheckGreen:   gatePassed,
		release.WorkflowCheckFailed:  gateFailed,
		release.WorkflowCheckMissing: gatePending,
		release.WorkflowCheckPending: gatePending,
	} {
		old := checkWorkflowAtCommit
		var asked string
		checkWorkflowAtCommit = func(workflow, sha string) release.WorkflowCheckResult {
			asked = workflow + "@" + sha
			return release.WorkflowCheckResult{Status: status, RunURL: "https://example/run", RunID: 1, Detail: "failure"}
		}
		var got gateVerdict
		captureStdout(t, func() {
			got = checkStableWorkflowGate(release.WorkflowBrowserSpecs, "browser-specs", "SKIP_BROWSER_SPECS", "v2026.12.3-rc.01", commit, commit[:12])
		})
		checkWorkflowAtCommit = old
		if got != want || asked != release.WorkflowBrowserSpecs+"@"+commit {
			t.Errorf("%s: verdict %v asked %q, want %v asked browser-specs.yaml@%s", status, got, asked, want, commit)
		}
	}
}
