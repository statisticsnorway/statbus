package release

import (
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/testgit"
	"gopkg.in/yaml.v3"
)

// recordVerdict runs the real writer, .github/scripts/ci-verdict-record.sh, as the CI Verdicts
// workflow does, against a clone whose origin is the bare repository `origin`.
func recordVerdict(t *testing.T, origin, workflowPath, displayTitle, headSHA, runID, conclusion string) {
	t.Helper()
	clone := t.TempDir()
	ledgerGit(t, "", "clone", "--quiet", origin, clone)
	script := filepath.Join(repoRootForRelease(t), ".github/scripts/ci-verdict-record.sh")
	cmd := exec.Command("bash", script)
	cmd.Env = append(testgit.Env(),
		"REPO_DIR="+clone,
		"WORKFLOW_PATH=.github/workflows/"+workflowPath,
		"WORKFLOW_NAME="+strings.TrimSuffix(workflowPath, ".yaml"),
		"DISPLAY_TITLE="+displayTitle,
		"HEAD_SHA="+headSHA,
		"RUN_ID="+runID,
		"RUN_ATTEMPT=1",
		"CONCLUSION="+conclusion,
		"HTML_URL=https://github.com/o/r/actions/runs/"+runID,
		"FINISHED_AT=2026-12-01T15:00:00Z",
	)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("ci-verdict-record.sh: %v\n%s", err, out)
	}
}

func ledgerGit(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", testgit.Args(args...)...)
	cmd.Dir = dir
	cmd.Env = testgit.Env()
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v\n%s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

// newLedgerOrigin is a bare repository with one code commit on master, standing in for GitHub.
func newLedgerOrigin(t *testing.T) string {
	t.Helper()
	origin := filepath.Join(t.TempDir(), "origin.git")
	ledgerGit(t, "", "init", "--quiet", "--bare", origin)
	work := t.TempDir()
	ledgerGit(t, "", "clone", "--quiet", origin, work)
	if err := os.WriteFile(filepath.Join(work, "README"), []byte("code\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	ledgerGit(t, work, "add", "README")
	ledgerGit(t, work, "commit", "--quiet", "-m", "code")
	ledgerGit(t, work, "push", "--quiet", "origin", "HEAD:refs/heads/master")
	return origin
}

// A run recorded by the writer is read back by the gate as green, filed under the commit the
// run exercised; failures and other commits are not.
func TestVerdictLedgerRoundTrip_wn4xaa(t *testing.T) {
	origin := newLedgerOrigin(t)
	const (
		pushed    = "1111111111111111111111111111111111111111"
		exercised = "2222222222222222222222222222222222222222"
		tip       = "3333333333333333333333333333333333333333"
	)
	recordVerdict(t, origin, WorkflowImages, "Images", pushed, "101", "success")
	recordVerdict(t, origin, WorkflowGoTest, "Go Test", pushed, "102", "failure")
	// Fast Tests runs by workflow_run, filed under the tip; its name says what it tested.
	recordVerdict(t, origin, WorkflowFastTests, "Fast Tests @ exercised-sha="+exercised, tip, "103", "success")

	reader := t.TempDir()
	ledgerGit(t, "", "clone", "--quiet", origin, reader)
	ledger := &gitLedger{repoDir: func() string { return reader }}

	r, ok := ledger.green(WorkflowImages, pushed)
	if !ok || r.Status != WorkflowCheckGreen || r.RunID != 101 || r.RunURL != "https://github.com/o/r/actions/runs/101" {
		t.Errorf("Images at the pushed commit = %+v, %v; want green run 101 from the ledger", r, ok)
	}
	if r, ok := ledger.green(WorkflowFastTests, exercised); !ok || r.RunID != 103 {
		t.Errorf("Fast Tests at the exercised commit = %+v, %v; want green run 103", r, ok)
	}
	for _, c := range []struct{ workflow, sha, why string }{
		{WorkflowGoTest, pushed, "a failed run is not settled by the ledger; REST decides"},
		{WorkflowFastTests, tip, "a workflow_run run is not evidence for the tip it is filed under"},
		{WorkflowHarnessSelftest, pushed, "no run recorded"},
	} {
		if r, ok := ledger.green(c.workflow, c.sha); ok {
			t.Errorf("%s at %s = %+v from the ledger; want no answer: %s", c.workflow, c.sha[:7], r, c.why)
		}
	}

	files := strings.Fields(ledgerGit(t, reader, "ls-tree", "-r", "--name-only", "origin/ci-verdicts"))
	want := []string{
		"verdicts/" + exercised + "/fast-tests.yaml@103.1.json",
		"verdicts/" + pushed + "/go-test.yaml@102.1.json",
		"verdicts/" + pushed + "/images.yaml@101.1.json",
	}
	sort.Strings(files)
	sort.Strings(want)
	if strings.Join(files, "\n") != strings.Join(want, "\n") {
		t.Errorf("ledger files = %v, want %v", files, want)
	}
	if parents := ledgerGit(t, reader, "rev-list", "--max-parents=0", "origin/ci-verdicts"); strings.Contains(parents, "\n") {
		t.Errorf("ci-verdicts has several roots: %q; want one orphan history", parents)
	}
	// The ledger shares no history with the code: merge-base finds no common commit and exits 1.
	mb := exec.Command("git", testgit.Args("merge-base", "origin/ci-verdicts", "origin/master")...)
	mb.Dir, mb.Env = reader, testgit.Env()
	if out, err := mb.Output(); err == nil {
		t.Errorf("ci-verdicts shares commit %s with master; want an orphan branch", out)
	}
}

// Writers finishing together all land: each adds its own file, and a refused push starts again
// from the branch as it now is.
func TestVerdictLedgerConcurrentWriters_wn4xaa(t *testing.T) {
	origin := newLedgerOrigin(t)
	const sha = "4444444444444444444444444444444444444444"
	workflows := []string{WorkflowImages, WorkflowGoTest, WorkflowHarnessSelftest, WorkflowAppBuildLint, WorkflowTestHardening}
	var wg sync.WaitGroup
	for i, wf := range workflows {
		wg.Add(1)
		go func(i int, wf string) {
			defer wg.Done()
			recordVerdict(t, origin, wf, wf, sha, string(rune('a'+i))+"1", "success")
		}(i, wf)
	}
	wg.Wait()
	reader := t.TempDir()
	ledgerGit(t, "", "clone", "--quiet", origin, reader)
	files := strings.Fields(ledgerGit(t, reader, "ls-tree", "-r", "--name-only", "origin/ci-verdicts"))
	if len(files) != len(workflows) {
		t.Fatalf("ledger holds %d files after %d concurrent writers: %v", len(files), len(workflows), files)
	}
}

// The gate answers a recorded success from the ledger without asking the REST API, and asks the
// REST API when the ledger holds no success.
func TestCheckWorkflowAtCommitReadsLedgerFirst_wn4xaa(t *testing.T) {
	const sha = "5555555555555555555555555555555555555555"
	var restCalls int
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		restCalls++
		_, _ = w.Write([]byte(`{"workflow_runs":[]}`))
	}))
	defer server.Close()

	saved := verdictLedger
	defer func() { verdictLedger = saved }()
	verdictLedger = func(workflow, commitSHA string) (WorkflowCheckResult, bool) {
		if workflow == WorkflowGoTest && commitSHA == sha {
			return WorkflowCheckResult{Status: WorkflowCheckGreen, RunID: 7}, true
		}
		return WorkflowCheckResult{}, false
	}
	savedBase := githubAPIBase
	defer func() { githubAPIBase = savedBase }()
	githubAPIBase = server.URL

	if r := CheckWorkflowAtCommit(WorkflowGoTest, sha); r.Status != WorkflowCheckGreen || r.RunID != 7 || restCalls != 0 {
		t.Errorf("recorded success: %+v after %d REST calls; want green run 7 and no REST call", r, restCalls)
	}
	if r := CheckWorkflowAtCommit(WorkflowImages, sha); r.Status != WorkflowCheckMissing || restCalls != 1 {
		t.Errorf("unrecorded: %+v after %d REST calls; want the REST answer (missing) from one call", r, restCalls)
	}
}

// The CI Verdicts workflow listens to exactly the workflows release gates read, by name.
func TestVerdictLedgerRecordsEveryGatedWorkflow_wn4xaa(t *testing.T) {
	root := repoRootForRelease(t)
	gated := []string{WorkflowImages, WorkflowFastTests, WorkflowGoTest, WorkflowHarnessSelftest,
		WorkflowAppBuildLint, WorkflowTestHardening, WorkflowTestSmoke, WorkflowRCSpeedTests, WorkflowBrowserSpecs, WorkflowLXDFleet,
		WorkflowUpgradeArcHarness, WorkflowFleetOrchestrator}
	var want []string
	for _, f := range gated {
		var doc struct {
			Name string `yaml:"name"`
		}
		b, err := os.ReadFile(filepath.Join(root, ".github/workflows", f))
		if err != nil {
			t.Fatal(err)
		}
		if err := yaml.Unmarshal(b, &doc); err != nil || doc.Name == "" {
			t.Fatalf("%s: no name (%v)", f, err)
		}
		want = append(want, doc.Name)
	}
	var verdicts struct {
		On struct {
			WorkflowRun struct {
				Workflows []string `yaml:"workflows"`
			} `yaml:"workflow_run"`
		} `yaml:"on"`
	}
	b, err := os.ReadFile(filepath.Join(root, ".github/workflows/ci-verdicts.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	if err := yaml.Unmarshal(b, &verdicts); err != nil {
		t.Fatal(err)
	}
	got := append([]string(nil), verdicts.On.WorkflowRun.Workflows...)
	sort.Strings(got)
	sort.Strings(want)
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Errorf("ci-verdicts.yaml listens to %q; the gated workflows are named %q", got, want)
	}
}
