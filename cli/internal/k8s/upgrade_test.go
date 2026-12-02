package k8s

import (
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/testgit"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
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

	g := &fakeGitOps{}
	u := &Upgrade{Repo: bare, RepoDir: filepath.Join(dir, "work"), Target: "bbbb2222", Log: io.Discard, GitOps: g,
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
		if err := SetCommitShort(u.RepoDir, u.Target); err != nil {
			return err
		}
		return u.ChartFrom(u.Target, u.RepoDir)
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
	again, err := u.commit("handover again", func() error { return SetCommitShort(u.RepoDir, u.Target) })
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

// Snapshot and restore copy pgdata/ only: the marker in statbus-tmp/ on the
// same volume survives a restore unchanged (owner decision 2026-12-02 13:41).
func TestSnapshotRestoreTouchPGDataOnly(t *testing.T) {
	if _, err := exec.LookPath("rsync"); err != nil {
		t.Skip("rsync not installed")
	}
	dir := t.TempDir()
	u := &Upgrade{DataDir: filepath.Join(dir, "data"), Home: filepath.Join(dir, "home"), ProjDir: filepath.Join(dir, "statbus"), Log: io.Discard}
	pg := u.PGDataDir()
	tmp := filepath.Join(u.DataDir, "statbus-tmp")
	for _, d := range []string{pg, tmp, u.ProjDir} {
		if err := os.MkdirAll(d, 0755); err != nil {
			t.Fatal(err)
		}
	}
	// /statbus/tmp is the data volume's statbus-tmp/ in the pod.
	if err := os.Symlink(tmp, filepath.Join(u.ProjDir, "tmp")); err != nil {
		t.Fatal(err)
	}
	write := func(path, s string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(s), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(pg, "PG_VERSION"), "18\n")
	write(filepath.Join(pg, "table"), "before\n")
	if err := u.writeMarker(upgrade.UpgradeFlag{CommitSHA: "bbbb2222", Source: "aaaa1111", Holder: HolderK8sUpgrader, Step: StepSnapshot}); err != nil {
		t.Fatal(err)
	}
	path, err := u.snapshot()
	if err != nil || path != filepath.Join(upgrade.SnapshotRoot(u.Home), "pre-upgrade-active") {
		t.Fatalf("snapshot %q %v", path, err)
	}
	if _, err := os.Stat(filepath.Join(path, "upgrade-in-progress.json")); !os.IsNotExist(err) {
		t.Fatal("the snapshot holds the marker")
	}
	write(filepath.Join(pg, "table"), "migrated\n")
	write(filepath.Join(pg, "new"), "x")
	f, _ := u.readMarker()
	f.Step, f.RollbackStep = upgrade.StepRollback, rbRestore
	if err := u.writeMarker(*f); err != nil {
		t.Fatal(err)
	}
	if err := u.restore(); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(filepath.Join(pg, "table")); string(b) != "before\n" {
		t.Fatalf("restored %q", b)
	}
	if _, err := os.Stat(filepath.Join(pg, "new")); !os.IsNotExist(err) {
		t.Fatal("restore kept a file the snapshot does not have")
	}
	got, err := upgrade.ReadFlagFile(u.ProjDir)
	if err != nil || got == nil || got.RollbackStep != rbRestore || got.Source != "aaaa1111" {
		t.Fatalf("marker after restore: %+v %v", got, err)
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
type fakeGitOps struct{ refreshes int }

func (f *fakeGitOps) Refresh() error {
	f.refreshes++
	return &APIError{Status: 403, Method: "PATCH", Path: "app"}
}
func (f *fakeGitOps) Applied(string) (bool, string, error) { return false, "", nil }
func (f *fakeGitOps) Unstick() error                       { return &APIError{Status: 403} }

// Each push asks the GitOps tool to read the repository, and a tool that
// refuses (no grant) does not fail the upgrade: it is noted once.
func TestRefreshAfterEveryPushToleratesNoGrant(t *testing.T) {
	var log strings.Builder
	g := &fakeGitOps{}
	u := &Upgrade{GitOps: g, Log: &log, Namespace: "statbus"}
	u.refresh()
	u.unstick()
	u.refresh()
	if g.refreshes != 2 {
		t.Fatalf("refreshes %d, want 2", g.refreshes)
	}
	if n := strings.Count(log.String(), "No grant on the GitOps object"); n != 1 {
		t.Fatalf("no-grant noted %d times, want once:\n%s", n, log.String())
	}
}
