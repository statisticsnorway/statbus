//go:build livedb

package upgrade

import (
	"context"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
)

// ac9968: one log file per upgrade row in tmp/logs, named
// <UTC time>-<id>-<version>-<16 base32>.log. These tests run the real moves
// against the live database's public.upgrade and a throwaway project dir.

func ac9968Conn(t *testing.T) *pgx.Conn {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	d := NewService(findProjDir(t), false, "test", "")
	if err := d.connect(ctx); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(d.Close)
	var db string
	if err := d.queryConn.QueryRow(ctx, "SELECT current_database()").Scan(&db); err != nil {
		t.Fatal(err)
	}
	if !is452KissAttemptDatabase(db) {
		t.Fatalf("refuse non-owned database %q", db)
	}
	return d.queryConn
}

// ac9968Row inserts a completed upgrade row for version pointing at stored and
// removes it after the test.
func ac9968Row(t *testing.T, conn *pgx.Conn, sha, version, stored string) int64 {
	t.Helper()
	ctx := context.Background()
	var id int64
	if err := conn.QueryRow(ctx, `INSERT INTO public.upgrade
	    (commit_sha, committed_at, summary, state, completed_at, commit_version, commit_tags, log_relative_file_path)
	    VALUES ($1, now(), 'ac9968 fixture', 'completed', now(), $2, ARRAY[$2], $3) RETURNING id`,
		sha, version, stored).Scan(&id); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		ctx := context.Background()
		_, _ = conn.Exec(ctx, "DELETE FROM public.upgrade_state_log WHERE upgrade_id=$1", id)
		if _, err := conn.Exec(ctx, "DELETE FROM public.upgrade WHERE id=$1", id); err != nil {
			t.Error(err)
		}
	})
	return id
}

func ac9968Stored(t *testing.T, conn *pgx.Conn, id int64) string {
	t.Helper()
	stored, err := rowLogOf(context.Background(), conn, id)
	if err != nil {
		t.Fatal(err)
	}
	return stored
}

func ac9968Write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}
}

func ac9968Read(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func ac9968Listing(t *testing.T, projDir string) []string {
	t.Helper()
	entries, err := os.ReadDir(LogsDir(projDir))
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

// Logs of earlier releases that a row points to move into tmp/logs under a
// RowLogName and the row follows; a move a crash interrupted after the row was
// pointed at its new name is finished; a file no row points to stays put; and
// ls tmp/logs lists the moved logs in time order.
func TestAc9968MoveRowLogsRenamesLogsOfEarlierReleases(t *testing.T) {
	conn := ac9968Conn(t)
	ctx := context.Background()
	projDir := t.TempDir()
	tmp := filepath.Join(projDir, "tmp")

	upgradeLog := "9001-v2026.11.0-20261101T100000Z.log"
	ac9968Write(t, filepath.Join(tmp, "upgrade-logs", upgradeLog), "upgrade narrative\n")
	ac9968Write(t, filepath.Join(tmp, "upgrade-logs", "9001-v2026.11.0-20261101T100000Z.bundle.txt"), "bundle\n")
	upgradeID := ac9968Row(t, conn, "ac99680000000000000000000000000000000001", "v2026.11.0", upgradeLog)

	installLog := "v2026.10.0-20261001T090000Z.log"
	ac9968Write(t, filepath.Join(tmp, "install-logs", installLog), "install narrative\n")
	installID := ac9968Row(t, conn, "ac99680000000000000000000000000000000002", "v2026.10.0", "install-logs/"+installLog)

	// The crash: journalled, row already pointed at the new name, file not moved.
	crashedOld := "9003-v2026.12.0-20261201T080000Z.log"
	ac9968Write(t, filepath.Join(tmp, "upgrade-logs", crashedOld), "crashed narrative\n")
	crashedNew := RowLogName(time.Date(2026, 12, 1, 8, 0, 0, 0, time.UTC), 9003, "v2026.12.0", NewLogToken())
	crashedID := ac9968Row(t, conn, "ac99680000000000000000000000000000000003", "v2026.12.0", crashedNew)
	if err := journalMove(projDir, "upgrade-logs/"+crashedOld, crashedNew); err != nil {
		t.Fatal(err)
	}

	// A database restore from before an earlier move rewound this row to its
	// old name; the file is already in tmp/logs.
	rewoundOld := "9005-v2026.8.0-20260801T070000Z.log"
	rewoundID := ac9968Row(t, conn, "ac99680000000000000000000000000000000005", "v2026.8.0", rewoundOld)
	rewoundNew := RowLogName(time.Date(2026, 8, 1, 7, 0, 0, 0, time.UTC), rewoundID, "v2026.8.0", NewLogToken())
	ac9968Write(t, filepath.Join(LogsDir(projDir), rewoundNew), "rewound narrative\n")

	unlinked := filepath.Join(tmp, "upgrade-logs", "9004-v2026.9.0-20260901T000000Z.log")
	ac9968Write(t, unlinked, "no row\n")

	if _, err := MoveRowLogs(ctx, conn, projDir); err != nil {
		t.Fatal(err)
	}

	got := ac9968Stored(t, conn, upgradeID)
	if !IsRowLogName(got) || !strings.HasPrefix(got, "20261101T100000Z-"+ac9968ID(upgradeID)+"-v2026.11.0-") {
		t.Fatalf("upgrade row points at %q", got)
	}
	if ac9968Read(t, filepath.Join(LogsDir(projDir), got)) != "upgrade narrative\n" {
		t.Fatal("the upgrade log did not move with its row")
	}
	if ac9968Read(t, filepath.Join(LogsDir(projDir), strings.TrimSuffix(got, ".log")+".bundle.txt")) != "bundle\n" {
		t.Fatal("the support bundle did not move beside its log")
	}
	got = ac9968Stored(t, conn, installID)
	if !strings.HasPrefix(got, "20261001T090000Z-"+ac9968ID(installID)+"-v2026.10.0-") ||
		ac9968Read(t, filepath.Join(LogsDir(projDir), got)) != "install narrative\n" {
		t.Fatalf("install row points at %q", got)
	}
	if ac9968Read(t, filepath.Join(LogsDir(projDir), crashedNew)) != "crashed narrative\n" {
		t.Fatal("the interrupted move was not finished")
	}
	if ac9968Stored(t, conn, crashedID) != crashedNew {
		t.Fatal("the interrupted move's row changed")
	}
	if ac9968Stored(t, conn, rewoundID) != rewoundNew {
		t.Fatalf("the rewound row points at %q, want the moved %q", ac9968Stored(t, conn, rewoundID), rewoundNew)
	}
	if ac9968Read(t, unlinked) != "no row\n" {
		t.Fatal("a log no row points to moved")
	}
	if _, err := os.Stat(logMovesJournalPath(projDir)); !os.IsNotExist(err) {
		t.Fatalf("journal left behind: %v", err)
	}
	listing := ac9968Listing(t, projDir)
	var logs []string
	for _, n := range listing {
		if strings.HasSuffix(n, ".log") {
			logs = append(logs, n)
		}
	}
	want := []string{"20260801T070000Z", "20261001T090000Z", "20261101T100000Z", "20261201T080000Z"}
	if len(logs) != 4 || !sort.StringsAreSorted(logs) {
		t.Fatalf("tmp/logs lists %v", logs)
	}
	for i, w := range want {
		if !strings.HasPrefix(logs[i], w) {
			t.Fatalf("tmp/logs lists %v, want times %v in order", logs, want)
		}
	}
}

func ac9968ID(i int64) string { return strconv.FormatInt(i, 10) }

// The running install links its id-0 log to the row: renamed when the row has
// no log, written on in the same file; appended whole when the row has one,
// with every line written before and after the link in the row's log.
func TestAc9968LinkInstallLogKeepsEveryLine(t *testing.T) {
	conn := ac9968Conn(t)
	ctx := context.Background()

	t.Run("row without a log", func(t *testing.T) {
		projDir := t.TempDir()
		id := ac9968Row(t, conn, "ac99680000000000000000000000000000000011", "v2026.12.1", "")
		if _, err := conn.Exec(ctx, "UPDATE public.upgrade SET state='available', completed_at=NULL, log_relative_file_path=NULL WHERE id=$1", id); err != nil {
			t.Fatal(err)
		}
		p := NewInstallLog(projDir, "v2026.12.1", time.Date(2026, 12, 3, 11, 30, 0, 0, time.UTC))
		defer p.Close()
		_, _ = p.File().Write([]byte("before the link\n"))
		if err := LinkInstallLog(ctx, conn, projDir, id, p); err != nil {
			t.Fatal(err)
		}
		_, _ = p.File().Write([]byte("after the link\n"))
		stored := ac9968Stored(t, conn, id)
		if stored != p.RelPath() || !strings.HasPrefix(stored, "20261203T113000Z-"+ac9968ID(id)+"-v2026.12.1-") {
			t.Fatalf("row points at %q, log is %q", stored, p.RelPath())
		}
		content := ac9968Read(t, filepath.Join(LogsDir(projDir), stored))
		if !strings.Contains(content, "before the link\nafter the link\n") {
			t.Fatalf("row log:\n%s", content)
		}
		if n := len(ac9968Listing(t, projDir)); n != 1 {
			t.Fatalf("tmp/logs has %d files, want the one row log", n)
		}
	})

	t.Run("row with a log", func(t *testing.T) {
		projDir := t.TempDir()
		rowLog := RowLogName(time.Date(2026, 12, 3, 10, 0, 0, 0, time.UTC), 1, "v2026.12.2", NewLogToken())
		ac9968Write(t, filepath.Join(LogsDir(projDir), rowLog), "upgrade service run\n")
		id := ac9968Row(t, conn, "ac99680000000000000000000000000000000012", "v2026.12.2", rowLog)
		p := NewInstallLog(projDir, "v2026.12.2", time.Date(2026, 12, 3, 11, 30, 0, 0, time.UTC))
		defer p.Close()
		_, _ = p.File().Write([]byte("install before the link\n"))
		if err := LinkInstallLog(ctx, conn, projDir, id, p); err != nil {
			t.Fatal(err)
		}
		_, _ = p.File().Write([]byte("install after the link\n"))
		if p.RelPath() != rowLog || ac9968Stored(t, conn, id) != rowLog {
			t.Fatalf("log is %q, row points at %q", p.RelPath(), ac9968Stored(t, conn, id))
		}
		content := ac9968Read(t, filepath.Join(LogsDir(projDir), rowLog))
		for _, line := range []string{"upgrade service run\n", "# === install log ", "install before the link\n", "install after the link\n"} {
			if !strings.Contains(content, line) {
				t.Fatalf("row log lacks %q:\n%s", line, content)
			}
		}
		if n := len(ac9968Listing(t, projDir)); n != 1 {
			t.Fatalf("tmp/logs has %d files, want the one row log", n)
		}
	})
}

// An id-0 log a crashed install left behind is linked by the next run: the
// rename finished when the row already points at its new name, and the whole
// file appended when the row has another log.
func TestAc9968AdoptOrphanInstallLogs(t *testing.T) {
	conn := ac9968Conn(t)
	ctx := context.Background()
	projDir := t.TempDir()
	start := time.Date(2026, 12, 3, 9, 0, 0, 0, time.UTC)

	// Crash between pointing the row and renaming the file.
	token := NewLogToken()
	orphanA := RowLogName(start, 0, "v2026.12.3", token)
	ac9968Write(t, filepath.Join(LogsDir(projDir), orphanA), "interrupted install A\n")
	idA := ac9968Row(t, conn, "ac99680000000000000000000000000000000021", "v2026.12.3", "")
	renamedA, _ := withRowID(orphanA, idA)
	if _, err := conn.Exec(ctx, "UPDATE public.upgrade SET log_relative_file_path=$1 WHERE id=$2", renamedA, idA); err != nil {
		t.Fatal(err)
	}

	// Crash before the link: the row has its own log.
	rowLogB := RowLogName(start.Add(time.Hour), 2, "v2026.12.4", NewLogToken())
	ac9968Write(t, filepath.Join(LogsDir(projDir), rowLogB), "service run B\n")
	idB := ac9968Row(t, conn, "ac99680000000000000000000000000000000022", "v2026.12.4", rowLogB)
	orphanB := RowLogName(start, 0, "v2026.12.4", NewLogToken())
	ac9968Write(t, filepath.Join(LogsDir(projDir), orphanB), "interrupted install B\n")

	// No row for this version: stays.
	orphanC := RowLogName(start, 0, "v2099.1.0", NewLogToken())
	ac9968Write(t, filepath.Join(LogsDir(projDir), orphanC), "no row\n")

	n, err := AdoptOrphanInstallLogs(ctx, conn, projDir, "")
	if err != nil {
		t.Fatal(err)
	}
	if n != 2 {
		t.Fatalf("adopted %d, want 2", n)
	}
	if ac9968Read(t, filepath.Join(LogsDir(projDir), renamedA)) != "interrupted install A\n" {
		t.Fatal("the interrupted rename was not finished")
	}
	content := ac9968Read(t, filepath.Join(LogsDir(projDir), rowLogB))
	if !strings.HasPrefix(content, "service run B\n# === install log "+orphanB) || !strings.HasSuffix(content, "interrupted install B\n") {
		t.Fatalf("row B log:\n%s", content)
	}
	if ac9968Stored(t, conn, idB) != rowLogB {
		t.Fatal("row B was repointed")
	}
	got := ac9968Listing(t, projDir)
	sort.Strings(got)
	want := []string{orphanC, renamedA, rowLogB}
	sort.Strings(want)
	if strings.Join(got, ",") != strings.Join(want, ",") {
		t.Fatalf("tmp/logs = %v, want %v", got, want)
	}
}

// The new binary's recovery boot continues the log the old release's binary
// began for the row in tmp/upgrade-logs: the log moves into tmp/logs, the row
// names it there, and the boot migrate's lines follow the old binary's lines
// in that one file. Seen on a guest upgrading v2026.12.1 to the ac9968 commit.
func TestAc9968RecoveryBootContinuesTheLogTheOldReleaseBegan(t *testing.T) {
	conn := ac9968Conn(t)
	ctx := context.Background()
	projDir := t.TempDir()
	stored := "7-v2026.12.1-20261204T235659Z.log"
	id := ac9968Row(t, conn, "ac99680000000000000000000000000000000007", "v2026.12.1", stored)
	oldLines := "M 23:57:36   Old binary exiting so the new binary can take over ...\n"
	ac9968Write(t, filepath.Join(projDir, "tmp", "upgrade-logs", stored), oldLines)
	ac9968Write(t, filepath.Join(projDir, "tmp", "upgrade-in-progress.json"),
		`{"id": `+strconv.FormatInt(id, 10)+`, "commit_sha": "ac99680000000000000000000000000000000007"}`)

	d := &Service{projDir: projDir, queryConn: conn}
	bootLog := d.openBootLog(ctx)
	if bootLog == nil {
		t.Fatal("the recovery boot opened no log for the flagged row")
	}
	bootLog.Write("Applying database migrations: 27 pending ...")
	bootLog.Close()

	now := ac9968Stored(t, conn, id)
	if !IsRowLogName(now) {
		t.Fatalf("row names %q, want a tmp/logs RowLogName", now)
	}
	if got := ac9968Listing(t, projDir); len(got) != 1 || got[0] != now {
		t.Fatalf("tmp/logs = %v, want only the row's log %s", got, now)
	}
	got := ac9968Read(t, filepath.Join(LogsDir(projDir), now))
	if !strings.HasPrefix(got, oldLines) || !strings.Contains(got, "Applying database migrations: 27 pending ...") {
		t.Fatalf("the row's log reads %q, want the old binary's lines followed by the boot migrate", got)
	}
}
