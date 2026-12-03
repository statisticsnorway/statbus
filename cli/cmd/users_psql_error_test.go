package cmd

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A failed save names its cause (the SQLSTATE) and never the submitted SQL.
func TestRunPsqlSQLNamesTheSQLStateNotTheSecret(t *testing.T) {
	bin := t.TempDir()
	script := "#!/bin/sh\ncat >/dev/null\necho 'ERROR:  25006' >&2\nexit 3\n"
	if err := os.WriteFile(filepath.Join(bin, "psql"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin)
	err := runPsqlSQL(t.TempDir(), []string{"psql"}, os.Environ(), "INSERT INTO auth.secrets VALUES ('jwt_secret', 's3cret-value');")
	if err == nil {
		t.Fatal("want an error")
	}
	if !strings.Contains(err.Error(), "SQLSTATE 25006 read_only_sql_transaction") || strings.Contains(err.Error(), "s3cret") {
		t.Fatalf("error = %q", err)
	}
}
