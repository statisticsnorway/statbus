package maintenance

import (
	"os"
	"path/filepath"
	"testing"
)

// An earlier release's layout: marker in ~/statbus-maintenance, the run log
// in tmp/logs, the live log link in tmp/.
func earlierLayout(t *testing.T) (projDir string) {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	projDir = filepath.Join(home, "statbus")
	must(t, os.MkdirAll(filepath.Join(projDir, "tmp", "logs"), 0o755))
	must(t, os.MkdirAll(filepath.Join(home, "statbus-maintenance"), 0o755))
	must(t, os.WriteFile(filepath.Join(home, "statbus-maintenance", "active"), []byte("upgrading"), 0o644))
	must(t, os.WriteFile(filepath.Join(projDir, "tmp", "logs", "run-abc.log"), []byte("line 1\n"), 0o644))
	must(t, os.Symlink("logs/run-abc.log", filepath.Join(projDir, "tmp", "upgrade-progress.log")))
	must(t, os.WriteFile(filepath.Join(projDir, "tmp", "monitor.json"), []byte("{}"), 0o644))
	return projDir
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func read(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	must(t, err)
	return string(b)
}

// While the old Caddy still has its old mounts, it serves the marker and the
// live log from the old paths, and the recreated Caddy finds both in the
// folder. A line appended under the new name shows under the old name.
func TestMoveIntoFolderServesBothCaddies(t *testing.T) {
	projDir := earlierLayout(t)
	must(t, MoveIntoFolder(projDir))

	if got := read(t, MarkerPath(projDir)); got != "upgrading" {
		t.Fatalf("marker in folder = %q, want the earlier marker's content", got)
	}
	if got := read(t, OldMarkerPath()); got != "upgrading" {
		t.Fatalf("earlier marker = %q, want it kept for the old Caddy", got)
	}
	f, err := os.OpenFile(filepath.Join(LogsDir(projDir), "run-abc.log"), os.O_APPEND|os.O_WRONLY, 0)
	must(t, err)
	_, err = f.WriteString("line 2\n")
	must(t, err)
	must(t, f.Close())

	want := "line 1\nline 2\n"
	if got := read(t, LiveLogLinkPath(projDir)); got != want {
		t.Fatalf("live log through the folder's link = %q, want %q", got, want)
	}
	if got := read(t, filepath.Join(projDir, "tmp", "upgrade-progress.log")); got != want {
		t.Fatalf("live log through the old link = %q, want %q", got, want)
	}

	// A second start changes nothing.
	must(t, MoveIntoFolder(projDir))
	if got := read(t, LiveLogLinkPath(projDir)); got != want {
		t.Fatalf("after a second move the live log = %q, want %q", got, want)
	}
}

// After the upgrade completes, only the folder is left, holding every run log.
func TestRetireOldPathsLeavesOnlyTheFolder(t *testing.T) {
	projDir := earlierLayout(t)
	must(t, MoveIntoFolder(projDir))
	// A log the earlier release wrote after the move, e.g. after a rollback.
	must(t, os.WriteFile(filepath.Join(projDir, "tmp", "logs", "run-def.log"), []byte("later\n"), 0o644))
	must(t, os.Remove(OldMarkerPath()))
	must(t, os.Remove(MarkerPath(projDir)))

	must(t, RetireOldPaths(projDir))

	for _, name := range []string{"run-abc.log", "run-def.log"} {
		if _, err := os.Stat(filepath.Join(LogsDir(projDir), name)); err != nil {
			t.Fatalf("run log %s not in the folder: %v", name, err)
		}
	}
	for _, old := range []string{
		filepath.Join(projDir, "tmp", "logs"),
		filepath.Join(projDir, "tmp", "upgrade-progress.log"),
		filepath.Join(projDir, "tmp", "monitor.json"),
		filepath.Dir(OldMarkerPath()),
	} {
		if _, err := os.Lstat(old); !os.IsNotExist(err) {
			t.Fatalf("%s still exists (err=%v)", old, err)
		}
	}
	if _, err := os.Stat(MarkerPath(projDir)); !os.IsNotExist(err) {
		t.Fatalf("retiring turned maintenance on: %v", err)
	}
}

// The recreated Caddy serves /monitor from the folder before the new release
// writes its first reading, so the move carries the earlier release's reading.
func TestMoveIntoFolderCarriesTheHealthReading(t *testing.T) {
	projDir := earlierLayout(t)
	must(t, os.WriteFile(filepath.Join(projDir, "tmp", "monitor.json"), []byte(`{"status":"upgrading"}`), 0o644))
	must(t, os.WriteFile(filepath.Join(projDir, "tmp", "monitor.status"), []byte("upgrading\n"), 0o644))
	must(t, os.WriteFile(filepath.Join(projDir, "tmp", "monitor.critical"), []byte("1\n"), 0o644))
	must(t, MoveIntoFolder(projDir))

	for name, want := range map[string]string{
		"monitor.json":     `{"status":"upgrading"}`,
		"monitor.status":   "upgrading\n",
		"monitor.critical": "1\n",
	} {
		if got := read(t, filepath.Join(Dir(projDir), name)); got != want {
			t.Errorf("%s in the folder = %q, want the earlier reading %q", name, got, want)
		}
	}

	// A reading the new release already wrote is newer and stays.
	must(t, os.WriteFile(filepath.Join(Dir(projDir), "monitor.status"), []byte("ok\n"), 0o644))
	must(t, MoveIntoFolder(projDir))
	if got := read(t, filepath.Join(Dir(projDir), "monitor.status")); got != "ok\n" {
		t.Fatalf("monitor.status after a second move = %q, want the newer reading kept", got)
	}
}
