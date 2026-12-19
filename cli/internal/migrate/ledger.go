package migrate

import (
	"fmt"
	"strings"
)

// lastLedgerSeparateVersion is the newest migration allowed to commit work outside the transaction
// that records it in db.migration. Each migration after it holds all its SQL in one transaction
// (or none, and migrate wraps it in one), so its work and its ledger row commit together:
// a kill leaves both or neither. The released migrations up to it that do not fit are listed in
// ledger_test.go with how each stays safe on a rerun.
const lastLedgerSeparateVersion int64 = 20261219005600

// migrationScriptWithLedger returns the psql script that runs a migration file with ledgerSQL in
// the transaction that commits the file's work, so the work and its db.migration row (INSERT on
// up, DELETE on down) commit together.
//   - A file whose SQL runs outside any explicit transaction is wrapped in one, with ledgerSQL
//     before its COMMIT.
//   - Otherwise ledgerSQL goes before the COMMIT or END that closes the file's last transaction,
//     which must be the file's last SQL statement.
//
// It reports whether all the file's SQL commits in that one transaction (atomic). A file with
// statements before its last transaction (an enum value committed before its use) is not atomic:
// those commit before the ledger row. Backslash meta-commands run on the client and do not count.
func migrationScriptWithLedger(src, ledgerSQL string) (script string, atomic bool, err error) {
	units := scanPsqlUnits(src)
	var sqlUnits []sqlUnit
	for _, u := range units {
		if !u.Meta {
			sqlUnits = append(sqlUnits, u)
		}
	}
	if len(sqlUnits) == 0 {
		// Comments only (a down with nothing to undo): the ledger statement is the whole change.
		return src + "\n" + ledgerSQL, true, nil
	}
	if strings.Contains(strings.ToUpper(src), "BEGIN ATOMIC") {
		return "", false, fmt.Errorf("the file uses BEGIN ATOMIC, whose statements this scanner does not follow")
	}

	opens := 0
	inTx := false
	outside := 0
	for _, u := range sqlUnits {
		switch {
		case isTxOpen(u):
			if inTx {
				return "", false, fmt.Errorf("a transaction opens inside another: %q", firstLine(u.Text))
			}
			inTx = true
			opens++
		case isTxClose(u):
			if !inTx {
				return "", false, fmt.Errorf("%q closes no open transaction", firstLine(u.Text))
			}
			inTx = false
		default:
			if !inTx {
				outside++
			}
		}
	}

	last := sqlUnits[len(sqlUnits)-1]
	if opens == 0 {
		if !strings.HasSuffix(strings.TrimSpace(last.Text), ";") {
			return "", false, fmt.Errorf("the last statement has no terminating semicolon")
		}
		return "BEGIN;\n" + src + "\n" + ledgerSQL + "COMMIT;\n", true, nil
	}
	if inTx {
		return "", false, fmt.Errorf("the file ends inside an open transaction")
	}
	if !isTxClose(last) || strings.HasPrefix(last.keyword(), "ROLLBACK") || strings.Contains(strings.ToUpper(last.Text), "CHAIN") {
		return "", false, fmt.Errorf("the file's last statement %q is not the COMMIT or END of its last transaction", firstLine(last.Text))
	}
	return src[:last.Start] + "\n" + ledgerSQL + src[last.Start:], opens == 1 && outside == 0, nil
}

func isTxOpen(u sqlUnit) bool {
	k := u.keyword()
	return k == "BEGIN" || k == "START" && u.secondKeyword() == "TRANSACTION"
}

func isTxClose(u sqlUnit) bool {
	k := u.keyword()
	return k == "COMMIT" || k == "END" || k == "ROLLBACK"
}

func firstLine(s string) string {
	s = strings.TrimSpace(stripLeadingComments(s))
	if i := strings.IndexByte(s, '\n'); i >= 0 {
		s = s[:i]
	}
	return s
}

// sqlLiteral quotes s as an SQL string literal (standard_conforming_strings, the default).
func sqlLiteral(s string) string {
	return "'" + strings.ReplaceAll(s, "'", "''") + "'"
}

// migrationStartedStatement opens a migration's psql session after its lock: it records the
// session's start, which ledgerInsertSQL turns into duration_ms.
const migrationStartedStatement = "SELECT extract(epoch FROM clock_timestamp()) AS migrate_started_epoch \\gset\n"

// ledgerInsertSQL records an applied migration inside its own transaction. The content_hash
// column is probed there, not before the file runs: the migration that adds the column
// (20260426220000) is recorded with its hash, in the transaction that added it.
func ledgerInsertSQL(version int64, filename, description, contentHash string) string {
	common := fmt.Sprintf("%d, %s, %s, round((extract(epoch FROM clock_timestamp()) - :migrate_started_epoch) * 1000)::integer",
		version, sqlLiteral(filename), sqlLiteral(description))
	return "SELECT EXISTS (SELECT FROM information_schema.columns WHERE table_schema = 'db' AND table_name = 'migration' AND column_name = 'content_hash') AS migrate_ledger_has_hash \\gset\n" +
		"\\if :migrate_ledger_has_hash\n" +
		"INSERT INTO db.migration (version, filename, description, duration_ms, content_hash) VALUES (" + common + ", " + sqlLiteral(contentHash) + ");\n" +
		"\\else\n" +
		"INSERT INTO db.migration (version, filename, description, duration_ms) VALUES (" + common + ");\n" +
		"\\endif\n"
}

// ledgerDeleteSQL removes a rolled-back migration's row inside its down file's transaction.
func ledgerDeleteSQL(version int64) string {
	return fmt.Sprintf("DELETE FROM db.migration WHERE version = %d;\n", version)
}
