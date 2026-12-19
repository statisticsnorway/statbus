package migrate

import (
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
)

// TestEveryMigrationCommitsWithItsLedgerRow: each migration file in the tree, up and down, gets a
// script whose db.migration statement sits in the transaction that commits the file's work. The
// files whose SQL does not all commit in that transaction are exactly these released ones, each
// safe to run again after a kill between its commits:
//   - 20260209080204 sets search_path for the session before its transaction (no data change).
//   - 20260218215337 commits ALTER TYPE ... ADD VALUE IF NOT EXISTS first (idempotent).
//   - 20260325114130 commits ALTER TYPE worker.task_state ADD VALUE 'interrupted' first; a rerun
//     after a kill between its two commits stops on "already exists", and an upgrade restores its
//     snapshot. Released 2026-03; not changed (released migrations are immutable).
//
// A migration after lastLedgerSeparateVersion that does not fit is refused by runMigrationFile.
func TestEveryMigrationCommitsWithItsLedgerRow(t *testing.T) {
	files, err := filepath.Glob("../../../migrations/*.*sql")
	if err != nil || len(files) < 1000 {
		t.Fatalf("found %d migration files (%v)", len(files), err)
	}
	var notAtomic []string
	for _, f := range files {
		if filepath.Base(f) == "post_restore.sql" {
			continue
		}
		src, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		script, atomic, err := migrationScriptWithLedger(string(src), "INSERT INTO db.migration_ledger_probe;\n")
		if err != nil {
			t.Errorf("%s: %v", filepath.Base(f), err)
			continue
		}
		if !atomic {
			notAtomic = append(notAtomic, filepath.Base(f))
		}
		// The ledger statement is the last statement before the final COMMIT.
		units := scanPsqlUnits(script)
		ledgerOnly := len(units) == 1 && strings.Contains(units[0].Text, "db.migration_ledger_probe")
		beforeCommit := len(units) >= 2 && strings.Contains(units[len(units)-2].Text, "db.migration_ledger_probe") && isTxClose(units[len(units)-1])
		if !ledgerOnly && !beforeCommit {
			t.Errorf("%s: the ledger statement is not just before the final COMMIT", filepath.Base(f))
		}
	}
	sort.Strings(notAtomic)
	want := []string{
		"20260209080204_fix_derive_concurrent_race_conditions.up.sql",
		"20260218215337_add_legal_relationship_import.up.sql",
		"20260325114130_add_interrupted_state_for_crash_recovery.up.psql",
	}
	if strings.Join(notAtomic, "\n") != strings.Join(want, "\n") {
		t.Errorf("files committing SQL outside their ledger transaction:\n%s\nwant:\n%s", strings.Join(notAtomic, "\n"), strings.Join(want, "\n"))
	}
}

func TestMigrationScriptWithLedgerPlacement(t *testing.T) {
	const ledger = "LEDGER;\n"
	cases := []struct {
		name, src, want string
		atomic          bool
	}{
		{
			name:   "one transaction: before its END",
			src:    "BEGIN;\nCREATE FUNCTION f() RETURNS int LANGUAGE plpgsql AS $$\nBEGIN\n  RETURN 1;\nEND;\n$$;\nEND;\n",
			want:   "BEGIN;\nCREATE FUNCTION f() RETURNS int LANGUAGE plpgsql AS $$\nBEGIN\n  RETURN 1;\nEND;\n$$;\nLEDGER;\n\nEND;\n",
			atomic: true,
		},
		{
			name:   "no transaction: wrapped in one",
			src:    "GRANT SELECT ON t TO r;\n",
			want:   "BEGIN;\nGRANT SELECT ON t TO r;\n\nLEDGER;\nCOMMIT;\n",
			atomic: true,
		},
		{
			name:   "a statement before the transaction commits on its own",
			src:    "ALTER TYPE e ADD VALUE 'x';\nBEGIN;\nSELECT 'END;';\nCOMMIT;\n",
			want:   "ALTER TYPE e ADD VALUE 'x';\nBEGIN;\nSELECT 'END;';\nLEDGER;\n\nCOMMIT;\n",
			atomic: false,
		},
		{
			name:   "meta-commands, comments and quoted semicolons do not count",
			src:    "\\set ON_ERROR_STOP on\n-- END;\nBEGIN;\n/* COMMIT; */ SELECT \"a;b\", E'it\\'s;' FROM (SELECT 1; ) x;\nEND;\n",
			want:   "\\set ON_ERROR_STOP on\n-- END;\nBEGIN;\n/* COMMIT; */ SELECT \"a;b\", E'it\\'s;' FROM (SELECT 1; ) x;\nLEDGER;\n\nEND;\n",
			atomic: true,
		},
	}
	for _, c := range cases {
		got, atomic, err := migrationScriptWithLedger(c.src, ledger)
		if err != nil {
			t.Errorf("%s: %v", c.name, err)
			continue
		}
		if got != c.want || atomic != c.atomic {
			t.Errorf("%s:\ngot  (atomic=%v) %q\nwant (atomic=%v) %q", c.name, atomic, got, c.atomic, c.want)
		}
	}

	for _, bad := range []string{
		"BEGIN;\nSELECT 1;\nEND;\nSELECT 2;\n",
		"BEGIN;\nSELECT 1;\n",
		"BEGIN;\nSELECT 1;\nROLLBACK;\n",
	} {
		if _, _, err := migrationScriptWithLedger(bad, ledger); err == nil {
			t.Errorf("%q: placed a ledger statement in a file whose work does not end with a COMMIT", bad)
		}
	}
}
