package release

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path"
	"strings"
	"sync"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/project"
)

// The CI verdict ledger (wn4xaa): every finished run of a gated workflow is written by
// .github/workflows/ci-verdicts.yaml to the orphan branch ci-verdicts, one file per run at
// verdicts/<sha>/<workflow file>@<run_id>.<attempt>.json. <sha> is the commit the run exercised
// (the exercised-sha marker for Fast Tests, head_sha otherwise), the same commit the REST lookups
// in workflow_check.go attribute a run to.
//
// It exists so release gates need no GitHub REST call for a result already known: `git fetch`
// has no hourly quota, the REST API does, and a release cut once stopped on its HTTP 403. The
// ledger answers only GREEN. Under the gate's any-green rule a success is final for the commit,
// so the ledger can settle it; pending and failed stay with the REST API, which also sees a
// rerun still in flight. A ledger that cannot be read answers nothing, and the REST lookup runs
// as before.
const (
	verdictLedgerBranch = "ci-verdicts"
	verdictLedgerRef    = "refs/remotes/origin/" + verdictLedgerBranch
	// verdictLedgerRefetchAfter bounds how stale a ledger miss may be: a lookup that misses
	// fetches again when the last fetch is older, so a long-running gate sees new verdicts.
	verdictLedgerRefetchAfter = 30 * time.Second
)

// ledgerVerdict is one run as the ledger records it.
type ledgerVerdict struct {
	SHA        string `json:"sha"`
	Workflow   string `json:"workflow"`
	RunID      int64  `json:"run_id"`
	RunAttempt int64  `json:"run_attempt"`
	Conclusion string `json:"conclusion"`
	HTMLURL    string `json:"html_url"`
}

// verdictLedger answers a green result from the ledger, or ok=false when it holds no success for
// the workflow at the commit. A package var so routing tests can stand in for the git fetch.
var verdictLedger = func(workflow, commitSHA string) (WorkflowCheckResult, bool) {
	return defaultLedger.green(workflow, commitSHA)
}

// gitLedger reads the ledger from a local clone, fetching the branch once per process and again
// after a miss once verdictLedgerRefetchAfter has passed.
type gitLedger struct {
	mu        sync.Mutex
	repoDir   func() string
	fetchedAt time.Time
}

var defaultLedger = &gitLedger{repoDir: project.Dir}

func (l *gitLedger) green(workflow, commitSHA string) (WorkflowCheckResult, bool) {
	// STATBUS_CI_VERDICTS=off makes every lookup ask the REST API, as before the ledger.
	if os.Getenv("STATBUS_CI_VERDICTS") == "off" {
		return WorkflowCheckResult{}, false
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	dir := l.repoDir()
	if l.fetchedAt.IsZero() {
		l.fetch(dir)
	}
	if r, ok := ledgerGreenAt(dir, verdictLedgerRef, workflow, commitSHA); ok {
		return r, true
	}
	if time.Since(l.fetchedAt) < verdictLedgerRefetchAfter {
		return WorkflowCheckResult{}, false
	}
	l.fetch(dir)
	return ledgerGreenAt(dir, verdictLedgerRef, workflow, commitSHA)
}

func (l *gitLedger) fetch(dir string) {
	l.fetchedAt = time.Now()
	cmd := exec.Command("git", "fetch", "--quiet", "--no-tags", "origin",
		"+refs/heads/"+verdictLedgerBranch+":"+verdictLedgerRef)
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0")
	_ = cmd.Run() // a failed fetch leaves the last fetched ledger, or none; REST answers the rest
}

// ledgerGreenAt reads the verdicts recorded for commitSHA under ref and returns the first
// successful run of workflow. Files are read by name: verdicts/<sha>/<workflow>@<run>.json.
func ledgerGreenAt(dir, ref, workflow, commitSHA string) (WorkflowCheckResult, bool) {
	prefix := "verdicts/" + commitSHA + "/"
	ls := exec.Command("git", "ls-tree", "--name-only", ref, prefix)
	ls.Dir = dir
	out, err := ls.Output()
	if err != nil {
		return WorkflowCheckResult{}, false
	}
	for _, name := range strings.Split(strings.TrimSpace(string(out)), "\n") {
		if !strings.HasPrefix(path.Base(name), workflow+"@") {
			continue
		}
		show := exec.Command("git", "cat-file", "blob", ref+":"+name)
		show.Dir = dir
		var body bytes.Buffer
		show.Stdout = &body
		if show.Run() != nil {
			continue
		}
		var v ledgerVerdict
		if json.Unmarshal(body.Bytes(), &v) != nil {
			continue
		}
		// The file's own fields must agree with where it is filed; a file that disagrees is not
		// evidence about this commit.
		if v.SHA != commitSHA || v.Workflow != workflow || v.Conclusion != "success" {
			continue
		}
		return WorkflowCheckResult{Status: WorkflowCheckGreen, RunURL: v.HTMLURL, RunID: v.RunID}, true
	}
	return WorkflowCheckResult{}, false
}
