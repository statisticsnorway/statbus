package upgrade

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// installSiteFlowDockerShim puts a docker on PATH that records each call's
// argv as one line in the returned log. Pulls fail when failPull is set (the
// version's images are unpublished); every `compose up` fails, which ends a
// flow right after its first start; `compose ps` reports only the proxy
// running, so a stop verifies.
func installSiteFlowDockerShim(t *testing.T, failPull bool) string {
	t.Helper()
	bin := t.TempDir()
	logPath := filepath.Join(bin, "docker.log")
	pull := "exit 0"
	if failPull {
		pull = `echo "manifest unknown" >&2; exit 1`
	}
	shim := `#!/bin/sh
printf '%s\n' "$*" >> "` + logPath + `"
case "$*" in
  "compose --profile all pull"*) ` + pull + ` ;;
  "compose up"*) echo "synthetic up failure" >&2; exit 1 ;;
  "compose ps"*) printf '%s\n' '{"ID":"proxy-container","Service":"proxy","State":"running"}' ;;
esac
exit 0
`
	if err := os.WriteFile(filepath.Join(bin, "docker"), []byte(shim), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	return logPath
}

// siteFlowDockerLines returns the shim log's lines.
func siteFlowDockerLines(t *testing.T, logPath string) []string {
	t.Helper()
	data, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatal(err)
	}
	return strings.Split(strings.TrimRight(string(data), "\n"), "\n")
}

// requireDockerLinesInOrder asserts the log holds want as consecutive lines.
func requireDockerLinesInOrder(t *testing.T, got []string, want ...string) {
	t.Helper()
	for i := 0; i+len(want) <= len(got); i++ {
		match := true
		for j := range want {
			if got[i+j] != want[j] {
				match = false
				break
			}
		}
		if match {
			return
		}
	}
	t.Fatalf("docker log lacks consecutive lines %q:\n%s", want, strings.Join(got, "\n"))
}

// newSiteFlowProject is a checkout whose ./sb succeeds (config generate).
func newSiteFlowProject(t *testing.T) *gitRepoFixture {
	t.Helper()
	git := newGitRepoFixture(t)
	if err := os.WriteFile(filepath.Join(git.dir, "sb"), []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	return git
}

// applyNewSbUpgrading fetches the version's images, then starts the database
// at the checkout's version without building (service.go:11207, 11231).
func TestApplyNewSbUpgradingPullsThenStartsDatabase(t *testing.T) {
	git := newSiteFlowProject(t)
	logPath := installSiteFlowDockerShim(t, false)
	d := &Service{projDir: git.dir}
	err := d.applyNewSbUpgrading(context.Background(), 1, git.newSHA, "rc.test", git.oldSHA, "", false, nil)
	if err == nil || !strings.Contains(err.Error(), "docker compose up -d db") {
		t.Fatalf("applyNewSbUpgrading error = %v, want the database start failure", err)
	}
	requireDockerLinesInOrder(t, siteFlowDockerLines(t, logPath),
		"compose --profile all pull",
		"compose up -d --no-build db",
	)
}

// A version whose images cannot be fetched fails at the pull
// (service.go:11207) and starts nothing.
func TestApplyNewSbUpgradingUnpublishedImagesFailAtPull(t *testing.T) {
	git := newSiteFlowProject(t)
	logPath := installSiteFlowDockerShim(t, true)
	d := &Service{projDir: git.dir}
	err := d.applyNewSbUpgrading(context.Background(), 1, git.newSHA, "rc.test", git.oldSHA, "", false, nil)
	if err == nil || !strings.Contains(err.Error(), "docker compose pull") {
		t.Fatalf("applyNewSbUpgrading error = %v, want the pull failure", err)
	}
	lines := siteFlowDockerLines(t, logPath)
	requireDockerLinesInOrder(t, lines, "compose --profile all pull")
	for _, line := range lines {
		if strings.HasPrefix(line, "compose up") {
			t.Fatalf("a failed pull started a service: %q", line)
		}
	}
}

// rollback stops every client and the database, then verifies them stopped,
// before it restores anything (service.go:14623).
func TestRollbackStopsEverythingAndVerifiesBeforeRestore(t *testing.T) {
	dir := t.TempDir()
	logPath := installSiteFlowDockerShim(t, false)
	seed := UpgradeFlag{ID: 355, Holder: HolderService, Phase: PhaseNewSbUpgrading, Step: StepMigrateUp}
	lock, err := acquireFlock(dir, seed)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(lock.Close)
	saved := exitProcess
	exitProcess = func(int) {}
	t.Cleanup(func() { exitProcess = saved })
	d := &Service{projDir: dir, flagLock: lock}
	_ = d.rollback(context.Background(), seed.ID, "rc.test", "", nil, "original failure", "", nil)
	requireDockerLinesInOrder(t, siteFlowDockerLines(t, logPath),
		"compose stop app worker rest db",
		"compose ps -a --format json",
	)
}
