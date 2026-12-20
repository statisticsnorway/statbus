package upgrade

import (
	"bufio"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"github.com/statisticsnorway/statbus/cli/internal/maintenance"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// Moving the logs of earlier releases into tmp/logs (ac9968).
//
// Before ac9968 an upgrade row's log lived in tmp/upgrade-logs/<id>-<ver>-<ts>.log
// (stored as the bare basename) or tmp/install-logs/<ver>-<ts>.log (stored as
// "install-logs/<name>"), and Caddy served the first directory by guessable
// name. MoveRowLogs gives every such log that a row points to a RowLogName in
// tmp/logs, with its support bundle and container logs beside it, and points
// the row at it. Files no row points to stay where they are, unlinked.
//
// A move survives a crash at any point. Each move is first written to the
// journal tmp/logs-moves.journal ("<old>\t<new>", paths relative to tmp/),
// then the row is pointed at the new name, then the file is renamed. A run
// first finishes every journalled move whose new file is missing while its
// old file is present, so a row never stays pointed at a file that is not
// there. The journal is emptied once every move in it is done.

const logMovesJournalName = "logs-moves.journal"

func logMovesJournalPath(projDir string) string {
	return filepath.Join(projDir, "tmp", logMovesJournalName)
}

// legacyLogTimeRE finds the UTC start time an earlier release put in a log
// name (<id>-<ver>-<ts>.log or <ver>-<ts>.log, with an optional -N suffix).
var legacyLogTimeRE = regexp.MustCompile(`-(\d{8}T\d{6}Z)(?:-\d+)?\.log$`)

// legacyLogFile returns the tmp/-relative path of the file a pre-ac9968
// stored value names, or "" when no such file is on disk.
func legacyLogFile(projDir, stored string) string {
	var candidates []string
	switch {
	case strings.HasPrefix(stored, "install-logs/"):
		candidates = []string{stored}
	case strings.Contains(stored, "/"):
		return "" // no earlier release stored any other shape
	default:
		candidates = []string{"upgrade-logs/" + stored, "install-logs/" + stored}
	}
	for _, rel := range candidates {
		if info, err := os.Stat(filepath.Join(projDir, "tmp", rel)); err == nil && info.Mode().IsRegular() {
			return rel
		}
	}
	return ""
}

// moveLogWithSiblings renames tmp/<oldRel> to <newName> in the run logs folder (LogsDir), and the
// support bundle (<stem>.bundle.txt) and container logs (<stem>.containers)
// that share its stem. Siblings that are absent or already moved are skipped.
func moveLogWithSiblings(projDir, oldRel, newName string) error {
	tmp := filepath.Join(projDir, "tmp")
	if err := os.MkdirAll(LogsDir(projDir), 0755); err != nil {
		return err
	}
	oldStem := strings.TrimSuffix(filepath.Join(tmp, oldRel), ".log")
	newStem := strings.TrimSuffix(filepath.Join(LogsDir(projDir), newName), ".log")
	for _, suffix := range []string{".bundle.txt", ".containers"} {
		if _, err := os.Lstat(oldStem + suffix); err == nil {
			if _, err := os.Lstat(newStem + suffix); errors.Is(err, os.ErrNotExist) {
				if err := os.Rename(oldStem+suffix, newStem+suffix); err != nil {
					return err
				}
			}
		}
	}
	if err := os.Rename(oldStem+".log", newStem+".log"); err != nil {
		return err
	}
	// The running Caddy may still be the earlier release's, showing this log
	// as its live log; see maintenance.FollowMovedLog.
	return maintenance.FollowMovedLog(projDir, oldRel, newStem+".log")
}

// finishJournalledMoves completes every journalled move whose row points at
// the new name while the new file is not there yet, and empties the journal.
// A journalled move whose row was never pointed at the new name is dropped:
// its file stays where the row still finds it.
func finishJournalledMoves(ctx context.Context, conn *pgx.Conn, projDir string) (finished int, err error) {
	path := logMovesJournalPath(projDir)
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	var moves [][2]string
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		parts := strings.SplitN(sc.Text(), "\t", 2)
		if len(parts) == 2 {
			moves = append(moves, [2]string{parts[0], parts[1]})
		}
	}
	_ = f.Close() // read-only handle
	if err := sc.Err(); err != nil {
		return 0, err
	}
	for _, m := range moves {
		oldRel, newName := m[0], m[1]
		newPath := filepath.Join(LogsDir(projDir), newName)
		if _, err := os.Stat(newPath); err == nil {
			continue
		}
		if _, err := os.Stat(filepath.Join(projDir, "tmp", oldRel)); err != nil {
			continue // neither file is there: nothing left to move
		}
		var pointed bool
		if err := conn.QueryRow(ctx,
			`SELECT EXISTS (SELECT FROM public.upgrade WHERE log_relative_file_path = $1)`,
			newName).Scan(&pointed); err != nil {
			return finished, fmt.Errorf("find the row of logs/%s: %w", newName, err)
		}
		if !pointed {
			continue
		}
		if err := moveLogWithSiblings(projDir, oldRel, newName); err != nil {
			return finished, fmt.Errorf("finish moving %s to logs/%s: %w", oldRel, newName, err)
		}
		finished++
	}
	return finished, os.Remove(path)
}

// journalMove records a move before the row is pointed at its new name.
func journalMove(projDir, oldRel, newName string) error {
	f, err := os.OpenFile(logMovesJournalPath(projDir), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	if _, err := fmt.Fprintf(f, "%s\t%s\n", oldRel, newName); err != nil {
		_ = f.Close() // the write error is what we report
		return err
	}
	if err := f.Sync(); err != nil {
		_ = f.Close() // the sync error is what we report
		return err
	}
	return f.Close()
}

// MoveRowLogs moves every log of an earlier release that an upgrade row
// points to into tmp/logs under a RowLogName, and points the row at it. It
// returns how many logs it moved. Safe to run on every start: a row already
// pointing at a RowLogName is left alone, and a move interrupted by a crash
// is finished first.
func MoveRowLogs(ctx context.Context, conn *pgx.Conn, projDir string) (int, error) {
	moved, err := finishJournalledMoves(ctx, conn, projDir)
	if err != nil {
		return moved, err
	}
	rows, err := conn.Query(ctx, `
		SELECT id, log_relative_file_path,
		       COALESCE(commit_tags[array_upper(commit_tags, 1)], commit_version, left(commit_sha, 8)),
		       COALESCE(started_at, completed_at, scheduled_at, discovered_at)
		  FROM public.upgrade
		 WHERE log_relative_file_path IS NOT NULL
		 ORDER BY id`)
	if err != nil {
		return moved, fmt.Errorf("list upgrade logs: %w", err)
	}
	type rowLog struct {
		id      int64
		stored  string
		version string
		at      sql.NullTime
	}
	var todo []rowLog
	for rows.Next() {
		var r rowLog
		if err := rows.Scan(&r.id, &r.stored, &r.version, &r.at); err != nil {
			rows.Close()
			return moved, fmt.Errorf("read upgrade log row: %w", err)
		}
		if !IsRowLogName(r.stored) {
			todo = append(todo, r)
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return moved, fmt.Errorf("list upgrade logs: %w", err)
	}
	for _, r := range todo {
		oldRel := legacyLogFile(projDir, r.stored)
		if oldRel == "" {
			// The file may have moved already while the row was rewound to its
			// earlier name, by a database restore from before the move. The
			// moved file keeps the row id and start time, so the row finds it.
			if moved, ok := movedLogOf(projDir, r.id, r.stored); ok {
				if _, err := conn.Exec(ctx,
					`UPDATE public.upgrade SET log_relative_file_path = $1 WHERE id = $2 AND log_relative_file_path = $3`,
					moved, r.id, r.stored); err != nil {
					return 0, fmt.Errorf("point upgrade %d at logs/%s: %w", r.id, moved, err)
				}
			}
			continue
		}
		start := time.Now().UTC()
		if m := legacyLogTimeRE.FindStringSubmatch(oldRel); m != nil {
			if t, err := time.Parse("20060102T150405Z", m[1]); err == nil {
				start = t
			}
		} else if r.at.Valid {
			start = r.at.Time
		}
		newName := BuildLogRelPath(r.id, r.version, start)
		if err := journalMove(projDir, oldRel, newName); err != nil {
			return moved, fmt.Errorf("journal moving %s: %w", oldRel, err)
		}
		tag, err := conn.Exec(ctx,
			`UPDATE public.upgrade SET log_relative_file_path = $1 WHERE id = $2 AND log_relative_file_path = $3`,
			newName, r.id, r.stored)
		if err != nil {
			return moved, fmt.Errorf("point upgrade %d at logs/%s: %w", r.id, newName, err)
		}
		if tag.RowsAffected() == 0 {
			continue // the row changed meanwhile; finishJournalledMoves drops this move
		}
		if err := moveLogWithSiblings(projDir, oldRel, newName); err != nil {
			return moved, fmt.Errorf("move %s to logs/%s: %w", oldRel, newName, err)
		}
		moved++
	}
	if _, err := finishJournalledMoves(ctx, conn, projDir); err != nil {
		return moved, err
	}
	return moved, nil
}

// movedLogOf finds the tmp/logs file that the log stored as stored (an
// earlier release's name) was moved to: the one RowLogName with its start
// time and row id.
func movedLogOf(projDir string, id int64, stored string) (string, bool) {
	m := legacyLogTimeRE.FindStringSubmatch(stored)
	if m == nil {
		return "", false
	}
	matches, _ := filepath.Glob(filepath.Join(LogsDir(projDir), fmt.Sprintf("%s-%d-*.log", m[1], id)))
	var names []string
	for _, path := range matches {
		if IsRowLogName(filepath.Base(path)) {
			names = append(names, filepath.Base(path))
		}
	}
	if len(names) != 1 {
		return "", false
	}
	return names[0], true
}

// openBootLog opens, for a recovery boot, the log of the upgrade whose flag is
// on disk, so the boot migrate narrates into the row's one log; nil on a fresh
// boot. The new binary boots here right after the old release's binary began
// the row's log under that release's name, so it first moves logs of earlier
// releases into tmp/logs: the row then names its log there, and this run and
// the rest of the upgrade append to that one file (ac9968).
func (d *Service) openBootLog(ctx context.Context) *ProgressLog {
	moveRowLogs(ctx, d.projDir, d.queryConn)
	flag, err := ReadFlagFile(d.projDir)
	if err != nil || flag == nil {
		return nil
	}
	return AppendProgressLog(d.projDir, d.loadLogRelPath(ctx, int64(flag.ID)))
}

// moveRowLogs runs MoveRowLogs on the service's poll and narrates what it did.
// A failure is reported and retried on the next poll: the logs stay readable
// where they are until then.
func moveRowLogs(ctx context.Context, projDir string, conn *pgx.Conn) {
	if conn == nil {
		return
	}
	moved, err := MoveRowLogs(ctx, conn, projDir)
	if moved > 0 {
		fmt.Printf("Moved %d upgrade log(s) into maintenance/logs under unguessable names\n", moved)
	}
	if err != nil {
		fmt.Printf("Moving upgrade logs into maintenance/logs ... failed, will retry next poll: %v\n", err)
	}
}
