package upgrade

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/jackc/pgx/v5"
)

// Linking an ./sb install log to its upgrade row (ac9968).
//
// ./sb install starts writing before the database answers, so it starts with
// a log whose row id is 0 (NewInstallLog). As soon as the database answers it
// finds or creates the row for the version it installs and links the log:
//
//   - The row has no log yet: the row is pointed at the install log's name
//     with the row id in place of 0 (same time, same token), then the file is
//     renamed to it. Writing continues in the same file.
//   - The row already has a log: the whole id-0 file is appended to it under
//     its own header and synced, writing continues in the row's log, and only
//     then is the id-0 file removed. No line is lost.
//
// A crash can leave an id-0 file behind at either point. AdoptOrphanInstallLogs,
// run by the next ./sb install and by the upgrade service, links it the same
// way: a row already pointed at the renamed name gets the rename finished, and
// any other id-0 file of a version that has a row is appended to the row's log.

// withRowID returns name with its row id replaced by id, keeping its time,
// version and token.
func withRowID(name string, id int64) (string, bool) {
	m := rowLogNameRE.FindStringSubmatch(name)
	if m == nil {
		return "", false
	}
	return fmt.Sprintf("%s-%d-%s-%s.log", m[1], id, m[3], m[4]), true
}

// appendLogFileInto appends the file at srcAbs to the open dst under a header
// naming it, and syncs dst.
func appendLogFileInto(dst *os.File, srcAbs string) error {
	src, err := os.Open(srcAbs)
	if err != nil {
		return err
	}
	defer func() { _ = src.Close() }() // read-only handle
	if _, err := fmt.Fprintf(dst, "# === install log %s, added to this row's log\n", filepath.Base(srcAbs)); err != nil {
		return err
	}
	if _, err := io.Copy(dst, src); err != nil {
		return err
	}
	return dst.Sync()
}

// appendLogFileIntoPath appends srcAbs to the file at dstAbs (see
// appendLogFileInto) and then removes srcAbs.
func appendLogFileIntoPath(dstAbs, srcAbs string) error {
	dst, err := os.OpenFile(dstAbs, os.O_APPEND|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	if err := appendLogFileInto(dst, srcAbs); err != nil {
		_ = dst.Close() // the append error is what we report
		return err
	}
	if err := dst.Close(); err != nil {
		return err
	}
	return os.Remove(srcAbs)
}

// rowLogOf reads the log a row points to.
func rowLogOf(ctx context.Context, conn *pgx.Conn, id int64) (string, error) {
	var stored *string
	if err := conn.QueryRow(ctx,
		`SELECT log_relative_file_path FROM public.upgrade WHERE id = $1`, id).Scan(&stored); err != nil {
		return "", err
	}
	if stored == nil {
		return "", nil
	}
	return *stored, nil
}

// pointRowAt points row id at name when it has no log or names a file that is
// not there, and reports whether it did.
func pointRowAt(ctx context.Context, conn *pgx.Conn, projDir string, id int64, name string) (bool, error) {
	stored, err := rowLogOf(ctx, conn, id)
	if err != nil {
		return false, err
	}
	if stored != "" {
		if !IsRowLogName(stored) && legacyLogFile(projDir, stored) != "" {
			return false, fmt.Errorf("upgrade %d still points at %s from an earlier release; MoveRowLogs moves it first", id, stored)
		}
		if _, err := os.Stat(UpgradeLogAbsPath(projDir, stored)); err == nil {
			return false, nil
		}
	}
	tag, err := conn.Exec(ctx,
		`UPDATE public.upgrade SET log_relative_file_path = $1
		  WHERE id = $2 AND log_relative_file_path IS NOT DISTINCT FROM $3`,
		name, id, nullIfEmpty(stored))
	if err != nil {
		return false, err
	}
	return tag.RowsAffected() == 1, nil
}

func nullIfEmpty(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}

// LinkInstallLog links the running install's log p to upgrade row id, as
// described above. Afterwards p writes to the row's log and p.RelPath() is
// its name.
func LinkInstallLog(ctx context.Context, conn *pgx.Conn, projDir string, id int64, p *ProgressLog) error {
	if p == nil || id <= 0 {
		return nil
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.file == nil {
		return nil
	}
	m := rowLogNameRE.FindStringSubmatch(p.relPath)
	if m == nil || m[2] != "0" {
		return nil // already linked
	}
	renamed, _ := withRowID(p.relPath, id)
	pointed, err := pointRowAt(ctx, conn, projDir, id, renamed)
	if err != nil {
		return fmt.Errorf("point upgrade %d at its install log: %w", id, err)
	}
	if pointed {
		newAbs := filepath.Join(LogsDir(projDir), renamed)
		if err := os.Rename(p.absPath, newAbs); err != nil {
			return fmt.Errorf("rename the install log to %s: %w", renamed, err)
		}
		p.relPath, p.absPath = renamed, newAbs
		refreshLegacySymlink(projDir, renamed)
		return nil
	}
	stored, err := rowLogOf(ctx, conn, id)
	if err != nil {
		return fmt.Errorf("read the log of upgrade %d: %w", id, err)
	}
	dstAbs := UpgradeLogAbsPath(projDir, stored)
	dst, err := os.OpenFile(dstAbs, os.O_APPEND|os.O_WRONLY, 0644)
	if err != nil {
		return fmt.Errorf("open the log of upgrade %d: %w", id, err)
	}
	if err := appendLogFileInto(dst, p.absPath); err != nil {
		_ = dst.Close() // the append error is what we report
		return fmt.Errorf("add the install log to the log of upgrade %d: %w", id, err)
	}
	oldFile, oldAbs := p.file, p.absPath
	p.file, p.relPath, p.absPath = dst, stored, dstAbs
	_ = oldFile.Close() // every byte it held is now in the row's log
	refreshLegacySymlink(projDir, stored)
	return os.Remove(oldAbs)
}

// AdoptOrphanInstallLogs links every id-0 log in tmp/logs left by an
// interrupted ./sb install whose version has an upgrade row, and returns how
// many it linked. skip names a log in use by the caller, left alone.
func AdoptOrphanInstallLogs(ctx context.Context, conn *pgx.Conn, projDir, skip string) (int, error) {
	entries, err := os.ReadDir(LogsDir(projDir))
	if errors.Is(err, os.ErrNotExist) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	var orphans []string
	for _, e := range entries {
		m := rowLogNameRE.FindStringSubmatch(e.Name())
		if m != nil && m[2] == "0" && e.Type().IsRegular() && e.Name() != skip {
			orphans = append(orphans, e.Name())
		}
	}
	sort.Strings(orphans) // oldest first, so a row's log reads in time order
	adopted := 0
	for _, name := range orphans {
		m := rowLogNameRE.FindStringSubmatch(name)
		version, token := m[3], m[4]
		srcAbs := filepath.Join(LogsDir(projDir), name)
		// A rename interrupted after the row was pointed at the new name.
		var id int64
		var stored string
		err := conn.QueryRow(ctx,
			`SELECT id, log_relative_file_path FROM public.upgrade
			  WHERE log_relative_file_path LIKE '%-' || $1 || '.log'`, token).Scan(&id, &stored)
		if err == nil {
			dstAbs := UpgradeLogAbsPath(projDir, stored)
			if _, statErr := os.Stat(dstAbs); errors.Is(statErr, os.ErrNotExist) {
				if err := os.Rename(srcAbs, dstAbs); err != nil {
					return adopted, err
				}
			} else if err := appendLogFileIntoPath(dstAbs, srcAbs); err != nil {
				return adopted, err
			}
			adopted++
			continue
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			return adopted, err
		}
		rows, err := conn.Query(ctx, `
			SELECT id, COALESCE(commit_version, ''), commit_tags
			  FROM public.upgrade ORDER BY id DESC`)
		if err != nil {
			return adopted, err
		}
		id = 0
		for rows.Next() {
			var rowID int64
			var cv string
			var tags []string
			if err := rows.Scan(&rowID, &cv, &tags); err != nil {
				rows.Close()
				return adopted, err
			}
			for _, v := range append([]string{cv}, tags...) {
				if v != "" && sanitizeVersion(v) == version {
					id = rowID
				}
			}
			if id != 0 {
				break
			}
		}
		rows.Close()
		if id == 0 {
			continue // no row for this version: the log stays unlinked
		}
		renamed, _ := withRowID(name, id)
		pointed, err := pointRowAt(ctx, conn, projDir, id, renamed)
		if err != nil {
			return adopted, err
		}
		if pointed {
			if err := os.Rename(srcAbs, filepath.Join(LogsDir(projDir), renamed)); err != nil {
				return adopted, err
			}
		} else {
			if stored, err = rowLogOf(ctx, conn, id); err != nil {
				return adopted, err
			}
			if err := appendLogFileIntoPath(UpgradeLogAbsPath(projDir, stored), srcAbs); err != nil {
				return adopted, err
			}
		}
		adopted++
	}
	return adopted, nil
}

// adoptOrphanInstallLogs runs AdoptOrphanInstallLogs on the service's poll.
// A failure is reported and retried on the next poll.
func adoptOrphanInstallLogs(ctx context.Context, projDir string, conn *pgx.Conn) {
	if conn == nil {
		return
	}
	n, err := AdoptOrphanInstallLogs(ctx, conn, projDir, "")
	if n > 0 {
		fmt.Printf("Linked %d interrupted install log(s) to their upgrade rows\n", n)
	}
	if err != nil {
		fmt.Printf("Linking interrupted install logs ... failed, will retry next poll: %v\n", strings.TrimSpace(err.Error()))
	}
}
