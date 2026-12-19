package release

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

// 1dyrs9: the PG suite's workflow was fast-tests.yaml until the rename to pg-tests.yaml. A release
// candidate tagged before it has its run only under the old file; the gate still finds it there,
// and a commit with a run under the new name is answered from that name.
func TestPGTestsGateFindsRunsUnderEitherName_1dyrs9(t *testing.T) {
	const before = "1111111111111111111111111111111111111111" // tested before the rename
	const after = "2222222222222222222222222222222222222222"  // tested after
	const neither = "3333333333333333333333333333333333333333"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"workflow_runs":[]}`))
	}))
	defer server.Close()
	savedBase := githubAPIBase
	defer func() { githubAPIBase = savedBase }()
	githubAPIBase = server.URL

	saved := verdictLedger
	defer func() { verdictLedger = saved }()
	var asked []string
	verdictLedger = func(workflow, commitSHA string) (WorkflowCheckResult, bool) {
		asked = append(asked, workflow+"@"+commitSHA[:4])
		switch {
		case workflow == WorkflowPGTestsBefore1dyrs9 && commitSHA == before:
			return WorkflowCheckResult{Status: WorkflowCheckGreen, RunID: 1}, true
		case workflow == WorkflowPGTests && commitSHA == after:
			return WorkflowCheckResult{Status: WorkflowCheckGreen, RunID: 2}, true
		}
		return WorkflowCheckResult{}, false
	}

	if r := CheckWorkflowAtCommit(WorkflowPGTests, before); r.Status != WorkflowCheckGreen || r.RunID != 1 {
		t.Errorf("commit tested as Fast Tests: %+v, want green run 1 found under %s", r, WorkflowPGTestsBefore1dyrs9)
	}
	if r := CheckWorkflowAtCommit(WorkflowPGTests, after); r.Status != WorkflowCheckGreen || r.RunID != 2 {
		t.Errorf("commit tested as PG Tests: %+v, want green run 2", r)
	}
	asked = nil
	if r := CheckWorkflowAtCommit(WorkflowPGTests, neither); r.Status != WorkflowCheckMissing {
		t.Errorf("commit with no run: %+v, want missing", r)
	}
	if len(asked) != 2 || asked[0] != WorkflowPGTests+"@3333" || asked[1] != WorkflowPGTestsBefore1dyrs9+"@3333" {
		t.Errorf("lookups for a commit with no run: %v, want the new name, then the old", asked)
	}
}
