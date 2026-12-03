package k8s

import (
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/testgit"
)

func gitIn(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", testgit.Args(args...)...)
	cmd.Dir = dir
	cmd.Env = testgit.Env()
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v: %s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

// The upgrader changes the version and the chart in one commit, survives a
// concurrent push by a person, and its rollback returns both to what they
// were while keeping the person's change.
func TestUpgradeCommitAndRevertKeepVersionAndChartTogether(t *testing.T) {
	dir := t.TempDir()
	// As in a Job: no git identity configured anywhere.
	t.Setenv("HOME", dir)
	t.Setenv("XDG_CONFIG_HOME", dir)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	t.Setenv("EMAIL", "")
	for _, k := range []string{"GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL"} {
		t.Setenv(k, "")
		os.Unsetenv(k)
	}
	// Refuse git's fallback identity (user@hostname) as a container without
	// a resolvable host name does.
	if err := os.WriteFile(filepath.Join(dir, ".gitconfig"), []byte("[user]\n\tuseConfigOnly = true\n"), 0644); err != nil {
		t.Fatal(err)
	}
	bare := filepath.Join(dir, "site.git")
	gitIn(t, dir, "init", "-q", "--bare", "-b", "master", bare)
	person := filepath.Join(dir, "person")
	gitIn(t, dir, "clone", "-q", bare, person)
	if err := SetCommitShort(person, "aaaa1111"); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(person, "chart"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(person, "chart", "Chart.yaml"), []byte("version: old\n"), 0644); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "add", "-A")
	gitIn(t, person, "commit", "-q", "-m", "install")
	gitIn(t, person, "push", "-q", "origin", "master")

	const target = "bbbb2222"
	g := &fakeGitOps{}
	u := &Upgrade{Repo: bare, RepoDir: filepath.Join(dir, "work"), Log: io.Discard, GitOps: g,
		ChartFrom: func(version, repo string) error {
			return os.WriteFile(filepath.Join(repo, "chart", "Chart.yaml"), []byte("version: "+version+"\n"), 0644)
		}}
	if err := u.clone(); err != nil {
		t.Fatal(err)
	}
	// A person pushes after the upgrader cloned: the upgrader's push must
	// rebase onto it, not lose it.
	if err := os.WriteFile(filepath.Join(person, "note.txt"), []byte("site note\n"), 0644); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "add", "-A")
	gitIn(t, person, "commit", "-q", "-m", "person")
	gitIn(t, person, "push", "-q", "origin", "master")

	rev, err := u.commit("handover", func() error {
		if err := SetCommitShort(u.RepoDir, target); err != nil {
			return err
		}
		return u.ChartFrom(target, u.RepoDir)
	})
	if err != nil {
		t.Fatal(err)
	}
	check := func(wantVersion, wantChart string) {
		t.Helper()
		gitIn(t, person, "pull", "-q")
		if v, _ := CommitShort(person); v != wantVersion {
			t.Errorf("version %q, want %q", v, wantVersion)
		}
		if b, _ := os.ReadFile(filepath.Join(person, "chart", "Chart.yaml")); string(b) != wantChart {
			t.Errorf("chart %q, want %q", b, wantChart)
		}
		if _, err := os.Stat(filepath.Join(person, "note.txt")); err != nil {
			t.Error("the person's concurrent change was lost")
		}
	}
	check("bbbb2222", "version: bbbb2222\n")
	if files := gitIn(t, person, "show", "--name-only", "--format=", rev); files != "chart/Chart.yaml\nvalues-site.yaml" {
		t.Errorf("handover commit changed %q, want chart and values together", files)
	}
	// A resumed step repeats its commit: the same desired state is no
	// new commit.
	again, err := u.commit("handover again", func() error { return SetCommitShort(u.RepoDir, target) })
	if err != nil || again != "" {
		t.Fatalf("repeated commit: rev %q err %v, want none", again, err)
	}
	if _, err := u.commit("rollback", func() error {
		if err := SetCommitShort(u.RepoDir, "aaaa1111"); err != nil {
			return err
		}
		return os.WriteFile(filepath.Join(u.RepoDir, "chart", "Chart.yaml"), []byte("version: old\n"), 0644)
	}); err != nil {
		t.Fatal(err)
	}
	check("aaaa1111", "version: old\n")
	if g.refreshes != 3 {
		t.Fatalf("refreshes %d after two pushes and one no-op, want 3", g.refreshes)
	}
}

// running.<service> is one line per service under one block, so each
// upgrader commit changes exactly the switches it means.
func TestSetRunningKeepsOtherLines(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, ValuesFile), []byte("commitShort: \"a\"\nproxy: {serviceType: ClusterIP}\n"), 0644); err != nil {
		t.Fatal(err)
	}
	for _, s := range []string{"rest", "app", "worker", "db"} {
		if err := SetRunning(dir, s, false); err != nil {
			t.Fatal(err)
		}
	}
	if err := SetRunning(dir, "rest", true); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(filepath.Join(dir, ValuesFile))
	want := "commitShort: \"a\"\nproxy: {serviceType: ClusterIP}\nrunning:\n  rest: true\n  app: false\n  worker: false\n  db: false\n"
	if string(b) != want {
		t.Fatalf("values:\n%s\nwant:\n%s", b, want)
	}
}

// The Flux adapter reads the revision formats Flux writes (seen on the box:
// artifact "main@sha1:<sha>", HelmRelease "0.0.1+<12 hex>.1").
func TestFluxAppliedMatchesFluxRevisionFormats(t *testing.T) {
	rev := "433208f7f1f3911df8392ff422d26c81c640a934"
	git := "main@sha1:" + rev
	if !fluxApplied(git, "0.0.1+433208f7f1f3.1", rev, true) {
		t.Error("applied revision not recognised")
	}
	if fluxApplied(git, "0.0.1+ec6263d5153e.1", rev, true) {
		t.Error("previous release taken for the new one")
	}
	if fluxApplied(git, "0.0.1+433208f7f1f3.1", rev, false) {
		t.Error("not-ready release taken as applied")
	}
	if fluxApplied("main@sha1:ec6263d5153e2318ce47d5067a35049f64beb23b", "0.0.1+433208f7f1f3.1", rev, true) {
		t.Error("source at another commit taken as applied")
	}
}

// fakeGitOps counts refreshes and answers like a tool without the grant.
type fakeGitOps struct {
	refreshes int
	stuck     string   // revision of a sync the tool still runs
	unsticks  []string // the desired revision of each Unstick call
}

func (f *fakeGitOps) Refresh() error {
	f.refreshes++
	return &APIError{Status: 403, Method: "PATCH", Path: "app"}
}
func (f *fakeGitOps) Applied(string) (bool, string, error) { return false, "", nil }
func (f *fakeGitOps) Unstick(desired string) (string, error) {
	f.unsticks = append(f.unsticks, desired)
	if f.stuck != "" && f.stuck != desired {
		ended := f.stuck
		f.stuck = ""
		return ended, nil
	}
	return "", nil
}

// Each push asks the GitOps tool to read the repository, and a tool that
// refuses (no grant) does not fail the upgrade: it is noted once.
func TestRefreshAfterEveryPushToleratesNoGrant(t *testing.T) {
	var log strings.Builder
	g := &fakeGitOps{}
	u := &Upgrade{GitOps: g, Log: &log, Namespace: "statbus"}
	u.refresh()
	u.refresh()
	if g.refreshes != 2 {
		t.Fatalf("refreshes %d, want 2", g.refreshes)
	}
	if n := strings.Count(log.String(), "No grant on the GitOps object"); n != 1 {
		t.Fatalf("no-grant noted %d times, want once:\n%s", n, log.String())
	}
}
