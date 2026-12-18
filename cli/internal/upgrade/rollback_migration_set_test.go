package upgrade

import (
	"context"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

// The restored snapshot is the source's database: its db.migration equals the
// source tree's migration set, and any difference is named (k7ajs4).
func TestMigrationSetMismatchEqualSetsPass(t *testing.T) {
	source := []int64{20260101000000, 20260102000000, 20260103000000}
	recorded := []int64{20260103000000, 20260101000000, 20260102000000}
	if err := migrationSetMismatch("470670e35abc", source, recorded); err != nil {
		t.Fatalf("equal sets: got %v, want nil", err)
	}
}

func TestMigrationSetMismatchNamesEveryDifference(t *testing.T) {
	source := []int64{20260101000000, 20260102000000, 20260103000000}
	// A stray target migration and an orphan recorded; one source migration absent.
	recorded := []int64{20260101000000, 20260103000000, 20261216182999, 19990101000000}
	err := migrationSetMismatch("470670e35abc", source, recorded)
	if err == nil {
		t.Fatal("differing sets: got nil, want a mismatch")
	}
	want := "ROLLBACK_MIGRATION_SET_MISMATCH: the restored db.migration differs from the source 470670e3's migrations: recorded but not in the source [19990101000000 20261216182999]; in the source but not recorded [20260102000000]"
	if err.Error() != want {
		t.Fatalf("mismatch message:\n got %s\nwant %s", err, want)
	}
}

// A rollback whose source commit does not resolve (the pre-upgrade ref is
// gone) leaves the verdict to the source restore, which fails on the same ref
// and ends in the git-corrupt terminal; the check reports a skip, not a
// mismatch (restore-broke-reattempt arc, a809c0aa3).
func TestVerifyRestoredMigrationSetSkipsWhenSourceCommitMissing(t *testing.T) {
	dir := t.TempDir()
	if out, err := exec.Command("git", "-C", dir, "init", "-q").CombinedOutput(); err != nil {
		t.Fatalf("git init: %v %s", err, out)
	}
	d := NewService(dir, false, "test", "")
	progress := NewUpgradeLog(dir, 1, "probe", time.Now().UTC())
	err := d.verifyRestoredMigrationSet(context.Background(), progress)
	progress.Close()
	if err != nil {
		t.Fatalf("got %v, want nil (skip; the source restore reports the missing ref)", err)
	}
	logText, _ := os.ReadFile(progress.AbsPath())
	if !strings.Contains(string(logText), "Checking the restored db.migration ... skipped: the source commit does not resolve") {
		t.Fatalf("progress log does not record the skip:\n%s", logText)
	}
}
