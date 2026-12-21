package upgrade

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/maintenance"
)

// The upgrade from a release older than the run logs folder (v2026.12.1 and
// before): that release's Caddy shows tmp/upgrade-progress.log, a link into
// tmp/upgrade-logs, until the upgrade recreates it. When the new binary moves
// that log into the maintenance folder, the old link must keep showing it,
// including the lines appended after the move (smoke 50577726080: HTTP 404
// from the move until Caddy was recreated).
func TestMovedEarlierLogStaysLiveForTheEarlierCaddy(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	projDir := t.TempDir()
	tmp := filepath.Join(projDir, "tmp")
	if err := os.MkdirAll(filepath.Join(tmp, "upgrade-logs"), 0o755); err != nil {
		t.Fatal(err)
	}
	old := "upgrade-logs/7-v2026.12.1-20261220T040000Z.log"
	if err := os.WriteFile(filepath.Join(tmp, old), []byte("before\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(old, filepath.Join(tmp, "upgrade-progress.log")); err != nil {
		t.Fatal(err)
	}
	if err := maintenance.MoveIntoFolder(projDir); err != nil {
		t.Fatal(err)
	}
	newName := "20261220T040000Z-7-v2026.12.1-abcdefghijklmnop.log"
	if err := moveLogWithSiblings(projDir, old, newName); err != nil {
		t.Fatal(err)
	}
	f, err := os.OpenFile(filepath.Join(LogsDir(projDir), newName), os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString("after\n"); err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(filepath.Join(tmp, "upgrade-progress.log"))
	if err != nil {
		t.Fatalf("the earlier Caddy's live log: %v", err)
	}
	if string(got) != "before\nafter\n" {
		t.Fatalf("the earlier Caddy's live log = %q, want both lines", got)
	}
	if err := maintenance.RetireOldPaths(projDir); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(LogsDir(projDir), newName)); err != nil {
		t.Fatalf("run log gone after retiring the earlier paths: %v", err)
	}
}
