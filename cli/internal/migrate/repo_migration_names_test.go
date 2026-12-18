package migrate

import (
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// Every up migration in the repository has a name the applier accepts. The
// runtime skips an invalid name with a WARN (listMigrationFiles, STATBUS-138),
// so an invalid name that ships is a migration that never runs (k7ajs4).
func TestRepoMigrationFilesAreValid(t *testing.T) {
	_, here, _, _ := runtime.Caller(0)
	root := filepath.Join(filepath.Dir(here), "..", "..", "..")
	bad, err := InvalidMigrationFiles(root)
	if err != nil {
		t.Fatal(err)
	}
	if len(bad) > 0 {
		t.Fatalf("migrations/ holds files the applier would skip:\n%s", strings.Join(bad, "\n"))
	}
}

func TestInvalidMigrationFilesNamesEachOffender(t *testing.T) {
	proj := t.TempDir()
	writeMigrationFile(t, proj, "20240101000000_valid.up.sql", "SELECT 1;")
	writeMigrationFile(t, proj, "20261216182999_bad_second.up.sql", "SELECT 2;")
	writeMigrationFile(t, proj, "20240102000000_x.down.sql", "SELECT 3;")
	bad, err := InvalidMigrationFiles(proj)
	if err != nil {
		t.Fatal(err)
	}
	if len(bad) != 1 || !strings.Contains(bad[0], "20261216182999_bad_second.up.sql") {
		t.Fatalf("got %q, want one entry naming 20261216182999_bad_second.up.sql", bad)
	}
}

func TestListMigrationFilesWarnNamesTheSkippedFile(t *testing.T) {
	proj := t.TempDir()
	writeMigrationFile(t, proj, "20261216182999_bad_second.up.sql", "SELECT 2;")
	warn := captureStderr(t, func() { _, _ = listMigrationFiles(proj) })
	if !strings.Contains(warn, "WARN: ignoring invalid migration file 20261216182999_bad_second.up.sql") {
		t.Fatalf("stderr: %s", warn)
	}
}
