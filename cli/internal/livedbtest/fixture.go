package livedbtest

import (
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
)

const (
	projectDirEnv = "STATBUS_LIVEDB_PROJECT_DIR"
	pinnedSBEnv   = "STATBUS_LIVEDB_PINNED_SB"
)

// Setup creates one detached scratch worktree and one identity-bearing sb binary
// for a live-database test package. Helper subprocesses inherit the two env vars
// and reuse the exact same fixture without reacquiring the cross-package lock.
func Setup(packageName string) (cleanup func(), err error) {
	if os.Getenv(projectDirEnv) != "" && os.Getenv(pinnedSBEnv) != "" {
		return func() {}, nil
	}

	realRoot, err := findProjectRoot()
	if err != nil {
		return nil, err
	}
	lockPath := filepath.Join(realRoot, "tmp", "live-database-tests.lock")
	if err := os.MkdirAll(filepath.Dir(lockPath), 0o755); err != nil {
		return nil, fmt.Errorf("create live-database lock directory: %w", err)
	}
	lock, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0o644)
	if err != nil {
		return nil, fmt.Errorf("open live-database package lock: %w", err)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		_ = lock.Close()
		return nil, fmt.Errorf("lock live-database package fixture: %w", err)
	}

	fixtureRoot, err := os.MkdirTemp("", "statbus-livedb-"+packageName+"-")
	if err != nil {
		_ = lock.Close()
		return nil, fmt.Errorf("create live-database fixture root: %w", err)
	}
	projectDir := filepath.Join(fixtureRoot, "project")
	// Maintenance flags are written under $HOME, not the project directory.
	// Compose can create $HOME/statbus-maintenance as root on CI; using the
	// runner's HOME both fails there and risks touching an operator's real flag.
	// Package tests and their subprocesses must share a private writable HOME.
	originalHome, hadHome := os.LookupEnv("HOME")
	privateHome := filepath.Join(fixtureRoot, "home")
	if err := os.Mkdir(privateHome, 0o700); err != nil {
		_ = os.RemoveAll(fixtureRoot)
		_ = lock.Close()
		return nil, fmt.Errorf("create live-database fixture home: %w", err)
	}
	homeChanged := false
	// pg_regress provisions statbus_seed, not POSTGRES_APP_DB. On CI the app
	// database lacks public.upgrade, while local app databases may contain
	// unrelated upgrade state. Clone the migrated seed for this package.
	fixtureDB := "statbus_livedb_" + strconv.Itoa(os.Getpid())
	createdDB := false
	cleanup = func() {
		if createdDB {
			_, _ = run(projectDir, filepath.Join(projectDir, "sb"), "psql", "-d", "postgres", "-c", "DROP DATABASE "+fixtureDB+" WITH (FORCE)")
		}
		cmd := exec.Command("git", "-C", realRoot, "worktree", "remove", "--force", projectDir)
		_ = cmd.Run()
		if homeChanged {
			if hadHome {
				_ = os.Setenv("HOME", originalHome)
			} else {
				_ = os.Unsetenv("HOME")
			}
		}
		_ = os.RemoveAll(fixtureRoot)
		_ = lock.Close()
	}
	fail := func(format string, args ...any) (func(), error) {
		cleanup()
		return nil, fmt.Errorf(format, args...)
	}

	if out, cmdErr := run(realRoot, "git", "worktree", "add", "--detach", projectDir, "HEAD"); cmdErr != nil {
		return fail("create detached live-database worktree: %v: %s", cmdErr, out)
	}
	configRoot := realRoot
	if _, statErr := os.Stat(filepath.Join(configRoot, ".env.config")); os.IsNotExist(statErr) {
		worktrees, listErr := run(realRoot, "git", "worktree", "list", "--porcelain")
		if listErr != nil {
			return fail("list worktrees for local config: %v: %s", listErr, worktrees)
		}
		var candidate string
		for _, line := range strings.Split(worktrees, "\n") {
			if strings.HasPrefix(line, "worktree ") {
				candidate = strings.TrimPrefix(line, "worktree ")
				continue
			}
			if line == "branch refs/heads/master" && candidate != "" {
				configRoot = candidate
				break
			}
		}
	}
	for _, name := range []string{".env.config", ".env.credentials"} {
		source := filepath.Join(configRoot, name)
		if _, statErr := os.Stat(source); statErr == nil {
			mode := os.FileMode(0o600)
			if name == ".env.config" {
				mode = 0o644
			}
			if copyErr := copyFile(source, filepath.Join(projectDir, name), mode); copyErr != nil {
				return fail("copy %s: %v", name, copyErr)
			}
		} else if !os.IsNotExist(statErr) {
			return fail("stat %s: %v", name, statErr)
		}
	}

	versionOut, cmdErr := run(projectDir, "git", "describe", "--tags", "--always", "--match", "v[0-9]*")
	if cmdErr != nil {
		versionOut = "dev"
	}
	commitOut, cmdErr := run(projectDir, "git", "rev-parse", "HEAD")
	if cmdErr != nil {
		return fail("resolve fixture commit: %v: %s", cmdErr, commitOut)
	}
	pinnedSB := filepath.Join(fixtureRoot, "pinned-sb")
	ldflags := fmt.Sprintf("-X 'github.com/statisticsnorway/statbus/cli/cmd.version=%s' -X 'github.com/statisticsnorway/statbus/cli/cmd.commit=%s'", strings.TrimSpace(versionOut), strings.TrimSpace(commitOut))
	if out, cmdErr := run(filepath.Join(projectDir, "cli"), "go", "build", "-ldflags", ldflags, "-o", pinnedSB, "."); cmdErr != nil {
		return fail("build pinned live-database sb: %v: %s", cmdErr, out)
	}
	if copyErr := copyFile(pinnedSB, filepath.Join(projectDir, "sb"), 0o755); copyErr != nil {
		return fail("install fixture sb: %v", copyErr)
	}
	if out, cmdErr := generateFixtureConfig(projectDir); cmdErr != nil {
		return fail("generate fixture config: %v: %s", cmdErr, out)
	}
	if out, cmdErr := run(projectDir, filepath.Join(projectDir, "sb"), "psql", "-d", "postgres", "-c", "CREATE DATABASE "+fixtureDB+" TEMPLATE statbus_seed"); cmdErr != nil {
		return fail("clone migrated statbus_seed for live-database tests (run ./dev.sh migrate-and-test pg first): %v: %s", cmdErr, out)
	}
	createdDB = true
	if out, cmdErr := run(projectDir, filepath.Join(projectDir, "sb"), "dotenv", "-f", ".env", "set", "POSTGRES_APP_DB", fixtureDB); cmdErr != nil {
		return fail("point fixture at dedicated test database: %v: %s", cmdErr, out)
	}
	if out, cmdErr := run(projectDir, filepath.Join(projectDir, "sb"), "psql", "-d", fixtureDB, "-t", "-A", "-c", "SELECT to_regclass('public.upgrade'), max(version) FROM db.migration"); cmdErr != nil || !strings.HasPrefix(strings.TrimSpace(out), "upgrade|") {
		return fail("dedicated live-database fixture is not migrated: %v: %s", cmdErr, out)
	}

	if err := os.Setenv(projectDirEnv, projectDir); err != nil {
		return fail("set fixture project env: %v", err)
	}
	if err := os.Setenv(pinnedSBEnv, pinnedSB); err != nil {
		return fail("set pinned sb env: %v", err)
	}
	if err := pinGoCaches(); err != nil {
		return fail("pin Go caches before moving HOME: %v", err)
	}
	if err := moveHome(privateHome); err != nil {
		return fail("set live-database fixture home: %v", err)
	}
	homeChanged = true
	return cleanup, nil
}

func generateFixtureConfig(projectDir string) (string, error) {
	if out, err := run(projectDir, filepath.Join(projectDir, "sb"), "config", "migrate"); err != nil {
		return out, err
	}
	return run(projectDir, filepath.Join(projectDir, "sb"), "config", "generate")
}

func ProjectDir() string { return os.Getenv(projectDirEnv) }
func PinnedSB() string   { return os.Getenv(pinnedSBEnv) }

func findProjectRoot() (string, error) {
	dir, err := os.Getwd()
	if err != nil {
		return "", err
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, "dev.sh")); err == nil {
			if _, err := os.Stat(filepath.Join(dir, "cli", "go.mod")); err == nil {
				return dir, nil
			}
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return "", fmt.Errorf("project root not found above %s", dir)
		}
		dir = parent
	}
}

func run(dir, name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	return strings.TrimSpace(string(out)), err
}

func copyFile(src, dst string, mode os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer func() { _ = in.Close() }()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}

// moveHome points HOME at dir for the rest of the test process, and turns Go
// telemetry off in it. Go keeps its telemetry under the user config
// directory, which follows HOME, and writes there on every go command; a
// detached telemetry process can keep writing after the command returns, so
// whoever removes dir would race it (93qhr5: t.TempDir cleanup failed with
// "directory not empty" under load). With the mode file saying off, a go
// command writes nothing into dir.
func moveHome(dir string) error {
	if err := os.Setenv("HOME", dir); err != nil {
		return err
	}
	config, err := os.UserConfigDir()
	if err != nil {
		return fmt.Errorf("user config dir under the moved HOME: %w", err)
	}
	// With XDG_CONFIG_HOME set, the config dir is not under dir: telemetry
	// then writes elsewhere and dir needs nothing.
	if rel, err := filepath.Rel(dir, config); err != nil || strings.HasPrefix(rel, "..") {
		return nil
	}
	modeDir := filepath.Join(config, "go", "telemetry")
	if err := os.MkdirAll(modeDir, 0o755); err != nil {
		return fmt.Errorf("create %s: %w", modeDir, err)
	}
	return os.WriteFile(filepath.Join(modeDir, "mode"), []byte("off"), 0o644)
}

// pinGoCaches fixes Go's module cache, build cache and GOPATH to the directories the
// package started with, before Setup moves HOME to a private directory. Go derives
// these from HOME when unset, so without this every `go` command the package runs
// afterwards (go/packages in TestTypedComposeAuthorityGate) starts from an empty cache
// and downloads every module again, and a network hiccup fails it (3k0ne3).
func pinGoCaches() error {
	names := []string{"GOMODCACHE", "GOCACHE", "GOPATH"}
	out, err := run(".", "go", append([]string{"env"}, names...)...)
	if err != nil {
		return fmt.Errorf("go env: %w: %s", err, out)
	}
	values := strings.Split(out, "\n")
	if len(values) != len(names) {
		return fmt.Errorf("go env returned %d values for %d names", len(values), len(names))
	}
	for i, name := range names {
		if err := os.Setenv(name, values[i]); err != nil {
			return fmt.Errorf("set %s: %w", name, err)
		}
	}
	return nil
}
