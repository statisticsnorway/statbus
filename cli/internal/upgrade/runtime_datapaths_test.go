package upgrade

import (
	"os"
	"path/filepath"
	"testing"
)

// TestDataPathsMatchTheOldHelpers: the server DataPaths names the same
// database volume and snapshot root dbVolumeName and backupRoot computed.
func TestDataPathsMatchTheOldHelpers(t *testing.T) {
	cases := []struct {
		name   string
		env    string
		pgdata string
	}{
		{"instance name set", "COMPOSE_INSTANCE_NAME=statbus-ma\n", "statbus-ma-db-data"},
		{"no .env", "", "statbus-db-data"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("HOME", home)
			projDir := t.TempDir()
			if c.env != "" {
				if err := os.WriteFile(filepath.Join(projDir, ".env"), []byte(c.env), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			d := &Service{projDir: projDir}
			pgdata, snapshots := d.runtime().DataPaths()
			if pgdata != c.pgdata || d.dbVolumeName() != c.pgdata {
				t.Fatalf("pgdata = %q, dbVolumeName = %q, want %q", pgdata, d.dbVolumeName(), c.pgdata)
			}
			if want := SnapshotRoot(home); snapshots != want || d.backupRoot() != want {
				t.Fatalf("snapshots = %q, backupRoot = %q, want %q", snapshots, d.backupRoot(), want)
			}
		})
	}
}
