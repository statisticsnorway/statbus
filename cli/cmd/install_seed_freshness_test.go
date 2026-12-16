package cmd

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// STATBUS-514: the Seed step decides from one direct read of the database
// (which of its tables exist, then whether they hold rows), not from how long
// it waited. These tests drive the production Seed step (checkSeedRestored +
// runSeedRestore through executeInstallStep) against a fake psql on PATH, so
// only the database's answers are scripted.

// seedStep is the Seed row of the install step table.
var seedStep = step{"Seed", checkSeedRestored, runSeedRestore}

// seedFreshnessProject builds a project dir whose .env points host-mode psql at
// a fake database, installs a fake psql that answers from script (the SQL is in
// $sql), and a fake ./sb that records whether the seed fetch was attempted.
func seedFreshnessProject(t *testing.T, script string) (dir string, sbInvoked func() bool) {
	t.Helper()
	dir = t.TempDir()
	env := "CADDY_DB_BIND_ADDRESS=127.0.0.1\nCADDY_DB_PORT=5432\nPOSTGRES_APP_DB=statbus_test\nPOSTGRES_ADMIN_USER=postgres\nPOSTGRES_ADMIN_PASSWORD=x\n"
	if err := os.WriteFile(filepath.Join(dir, ".env"), []byte(env), 0600); err != nil {
		t.Fatal(err)
	}
	// A real install tree ships migrations, so disk is ahead of an empty database.
	if err := os.MkdirAll(filepath.Join(dir, "migrations"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "migrations", "20260101000000_first.up.sql"), []byte("select 1;\n"), 0600); err != nil {
		t.Fatal(err)
	}
	marker := filepath.Join(dir, "sb-invoked")
	if err := os.WriteFile(filepath.Join(dir, "sb"), []byte("#!/bin/sh\necho \"$*\" >> '"+marker+"'\nexit 0\n"), 0700); err != nil {
		t.Fatal(err)
	}
	bin := t.TempDir()
	// Each read the step makes is appended to the read log, ended by a line
	// holding only "--", so a test can state which reads the step made.
	body := "#!/bin/sh\nsql=\"$* $(cat)\"\nprintf '%s\\n--\\n' \"$sql\" >> '" + filepath.Join(dir, "psql-reads") + "'\n" + script
	if err := os.WriteFile(filepath.Join(bin, "psql"), []byte(body), 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("DOCKER_PSQL", "0")
	t.Setenv("STATBUS_DB_SEED_NO_FETCH", "")
	old := checkDBHealthyFn
	checkDBHealthyFn = func(string) bool { return true }
	t.Cleanup(func() { checkDBHealthyFn = old })
	return dir, func() bool {
		_, err := os.Stat(marker)
		return err == nil
	}
}

// psqlReads lists the reads the fake psql answered, in order (seedFreshnessProject).
func psqlReads(t *testing.T, dir string) []string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dir, "psql-reads"))
	if err != nil {
		t.Fatal(err)
	}
	reads := strings.Split(strings.TrimSuffix(string(b), "\n--\n"), "\n--\n")
	return reads
}

// The step decides from the database's first answer (STATBUS-514). Its check
// reads the database once (which tables exist, then, when any exists, whether
// they hold rows), and the restore reads it once more right before it
// overwrites anything (runSeedRestore). A retry would show as a further read.
func TestSeedStepRestoresAtOnceOnAnEmptyDatabase(t *testing.T) {
	cases := map[string]struct {
		script string
		reads  []string // a substring each read holds, in order
	}{
		"no tables yet": {`case "$sql" in
  *to_regclass*) echo "" ;;
  *) echo "unexpected query: $sql" >&2; exit 3 ;;
esac
`, []string{"to_regclass", "to_regclass"}},
		"tables present, no rows": {`case "$sql" in
  *to_regclass*) echo "db.migration,public.statistical_unit,public.legal_unit,public.establishment,public.import_job" ;;
  *"FROM db.migration"*) echo f ;;
  *) echo "unexpected query: $sql" >&2; exit 3 ;;
esac
`, []string{"to_regclass", "FROM db.migration", "to_regclass", "FROM db.migration"}},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			dir, sbInvoked := seedFreshnessProject(t, tc.script)
			alreadyDone, err := executeInstallStep(seedStep, dir, func() {})
			if alreadyDone || err != nil {
				t.Fatalf("an empty database must get the seed restore: alreadyDone=%v err=%v", alreadyDone, err)
			}
			if !sbInvoked() {
				t.Fatal("the seed fetch and restore must run on an empty database")
			}
			reads := psqlReads(t, dir)
			if len(reads) != len(tc.reads) {
				t.Fatalf("the Seed step read the database %d times, want %d (%v):\n%s", len(reads), len(tc.reads), tc.reads, strings.Join(reads, "\n--\n"))
			}
			for i, want := range tc.reads {
				if !strings.Contains(reads[i], want) {
					t.Fatalf("read %d of the Seed step is not the %q read:\n%s", i+1, want, reads[i])
				}
			}
		})
	}
}

func TestSeedStepSkipsADatabaseWithUserRows(t *testing.T) {
	dir, sbInvoked := seedFreshnessProject(t, `case "$sql" in
  *to_regclass*) echo "public.statistical_unit,public.legal_unit,public.establishment,public.import_job" ;;
  *"FROM public.statistical_unit"*) echo t ;;
  *) echo "unexpected query: $sql" >&2; exit 3 ;;
esac
`)
	alreadyDone, err := executeInstallStep(seedStep, dir, func() {})
	if !alreadyDone || err != nil || sbInvoked() {
		t.Fatalf("a database holding user rows keeps its data: alreadyDone=%v err=%v restoreAttempted=%v", alreadyDone, err, sbInvoked())
	}
}

func TestSeedStepSkipsADatabaseWithAppliedMigrations(t *testing.T) {
	dir, sbInvoked := seedFreshnessProject(t, `case "$sql" in
  *to_regclass*) echo "db.migration" ;;
  *"FROM db.migration"*) echo t ;;
  *) echo "unexpected query: $sql" >&2; exit 3 ;;
esac
`)
	alreadyDone, err := executeInstallStep(seedStep, dir, func() {})
	if !alreadyDone || err != nil || sbInvoked() {
		t.Fatalf("a schema a migration has touched keeps its schema: alreadyDone=%v err=%v restoreAttempted=%v", alreadyDone, err, sbInvoked())
	}
}

func TestSeedStepStopsWhenTheDatabaseCannotBeRead(t *testing.T) {
	dir, sbInvoked := seedFreshnessProject(t, `echo 'psql: error: connection to server at "127.0.0.1", port 5432 failed: Connection refused' >&2; exit 2
`)
	alreadyDone, err := executeInstallStep(seedStep, dir, func() {})
	if alreadyDone {
		t.Fatal("an unread database is not a decision that the seed is done")
	}
	if _, fatal := stepRunOutcome(err); !fatal {
		t.Fatalf("a failed database read must stop the install at the Seed step, got err=%v", err)
	}
	if sbInvoked() {
		t.Fatal("the seed restore must not run over a database that could not be read")
	}
}

// The Seed step names the seed image it fetches: the tag `./sb db seed fetch`
// pulls, from the installation's COMMIT_SHORT.
func TestSeedStepNamesTheSeedImageItFetches(t *testing.T) {
	dir, _ := seedFreshnessProject(t, `case "$sql" in
  *to_regclass*) echo "" ;;
  *) echo "unexpected query: $sql" >&2; exit 3 ;;
esac
`)
	f, err := os.OpenFile(filepath.Join(dir, ".env"), os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString("COMMIT_SHORT=6de3d275\n"); err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	out := captureStdout(t, func() {
		if _, err := executeInstallStep(seedStep, dir, func() {}); err != nil {
			t.Fatalf("seed step: %v", err)
		}
	})
	want := "  Fetching seed from the seed image ghcr.io/statisticsnorway/statbus-seed:6de3d275 ...\n"
	if !strings.Contains(out, want) {
		t.Fatalf("seed step output:\n%s\nwant the line:\n%s", out, want)
	}
}
