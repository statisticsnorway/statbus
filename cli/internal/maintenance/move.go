package maintenance

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// MoveIntoFolder brings what an earlier release left for Caddy into the
// folder, and leaves the old paths in place. It runs first when this release
// starts (the upgrade service and ./sb install), before anything opens a log,
// and does nothing once the old paths are gone.
//
// The old paths stay because during the upgrade that introduces the folder,
// the running Caddy still has the earlier release's mounts until the upgrade
// recreates it: it reads the marker at ~/statbus-maintenance/active and the
// live log through tmp/upgrade-progress.log. So:
//   - each run log is hard-linked, not copied: both names are one file, and
//     the lines this release appends under the new name are the lines the
//     old Caddy serves under the old name;
//   - the marker is copied, so the recreated Caddy finds it in the folder;
//   - the live log link is made in the folder with the same relative target.
//
// RetireOldPaths removes the old paths once the recreated Caddy serves.
func MoveIntoFolder(projDir string) error {
	if err := os.MkdirAll(LogsDir(projDir), 0o755); err != nil {
		return fmt.Errorf("create %s: %w", LogsDir(projDir), err)
	}
	if err := linkLogs(oldLogsDir(projDir), LogsDir(projDir)); err != nil {
		return err
	}
	if content, err := os.ReadFile(OldMarkerPath()); err == nil {
		if _, statErr := os.Lstat(MarkerPath(projDir)); errors.Is(statErr, fs.ErrNotExist) {
			if err := os.WriteFile(MarkerPath(projDir), content, 0o644); err != nil {
				return fmt.Errorf("copy maintenance marker into %s: %w", MarkerPath(projDir), err)
			}
		}
	} else if !errors.Is(err, fs.ErrNotExist) {
		return fmt.Errorf("read earlier maintenance marker %s: %w", OldMarkerPath(), err)
	}
	// The health reading is copied as a unit, so the recreated Caddy serves
	// /monitor before this release writes its first reading. A reading already
	// in the folder is newer and stays.
	if _, err := os.Lstat(filepath.Join(Dir(projDir), readingName)); errors.Is(err, fs.ErrNotExist) {
		for _, name := range readingFiles {
			content, err := os.ReadFile(filepath.Join(oldTmpDir(projDir), name))
			if errors.Is(err, fs.ErrNotExist) {
				continue
			} else if err != nil {
				return fmt.Errorf("read earlier health reading: %w", err)
			}
			// monitor.json last: its presence marks the reading complete.
			if err := os.WriteFile(filepath.Join(Dir(projDir), name), content, 0o644); err != nil {
				return fmt.Errorf("copy health reading into %s: %w", Dir(projDir), err)
			}
		}
	} else if err != nil {
		return fmt.Errorf("check health reading in %s: %w", Dir(projDir), err)
	}
	// A link into tmp/upgrade-logs (releases before the run logs folder) gets
	// its folder link when the upgrade moves that log (FollowMovedLog and the
	// row log it then opens).
	oldLink := filepath.Join(oldTmpDir(projDir), liveLogName)
	if target, err := os.Readlink(oldLink); err == nil && strings.HasPrefix(target, logsName+string(os.PathSeparator)) {
		if _, statErr := os.Lstat(LiveLogLinkPath(projDir)); errors.Is(statErr, fs.ErrNotExist) {
			if err := os.Symlink(target, LiveLogLinkPath(projDir)); err != nil {
				return fmt.Errorf("link %s: %w", LiveLogLinkPath(projDir), err)
			}
		}
	}
	return nil
}

// FollowMovedLog keeps the earlier Caddy's live log working when the upgrade
// moves a log of a release older than the run logs folder, from
// tmp/<oldRel> (tmp/upgrade-logs/...) to newAbs in the folder's logs/. That
// Caddy reads tmp/upgrade-progress.log, which points at tmp/<oldRel>; when it
// does, the moved file is hard-linked to tmp/logs/<its name> and the link
// pointed there, so lines appended after the move keep showing. Nothing is
// done once the earlier paths are retired.
func FollowMovedLog(projDir, oldRel, newAbs string) error {
	oldLink := filepath.Join(oldTmpDir(projDir), liveLogName)
	target, err := os.Readlink(oldLink)
	if err != nil || filepath.Clean(target) != filepath.Clean(oldRel) {
		return nil
	}
	name := filepath.Base(newAbs)
	if err := os.MkdirAll(oldLogsDir(projDir), 0o755); err != nil {
		return fmt.Errorf("create %s: %w", oldLogsDir(projDir), err)
	}
	to := filepath.Join(oldLogsDir(projDir), name)
	if _, err := os.Lstat(to); errors.Is(err, fs.ErrNotExist) {
		if err := os.Link(newAbs, to); err != nil {
			return fmt.Errorf("link moved log into %s: %w", to, err)
		}
	}
	_ = os.Remove(oldLink) // replaced just below
	if err := os.Symlink(filepath.Join(logsName, name), oldLink); err != nil {
		return fmt.Errorf("link %s: %w", oldLink, err)
	}
	return nil
}

// linkLogs hard-links every file under src into dst, keeping subfolders.
// Names already in dst are left as they are.
func linkLogs(src, dst string) error {
	err := filepath.WalkDir(src, func(path string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		to := filepath.Join(dst, rel)
		if entry.IsDir() {
			return os.MkdirAll(to, 0o755)
		}
		if !entry.Type().IsRegular() {
			return nil
		}
		if _, err := os.Lstat(to); err == nil {
			return nil
		}
		if err := os.Link(path, to); err != nil {
			return fmt.Errorf("link run log %s into %s: %w", path, to, err)
		}
		return nil
	})
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	return err
}

// RetireOldPaths removes the paths earlier releases used for Caddy: tmp/logs,
// tmp/upgrade-progress.log, tmp/monitor.*, and ~/statbus-maintenance. It runs
// after an upgrade completes, when the recreated Caddy serves from the folder,
// and on ./sb install. The run logs live on under logs/ in the folder, since
// MoveIntoFolder linked them first; it links them again so no log written
// since is lost. It does not copy the old marker: by now maintenance is off,
// and turning it off removed the marker in both places.
func RetireOldPaths(projDir string) error {
	if err := os.MkdirAll(LogsDir(projDir), 0o755); err != nil {
		return fmt.Errorf("create %s: %w", LogsDir(projDir), err)
	}
	if err := linkLogs(oldLogsDir(projDir), LogsDir(projDir)); err != nil {
		return err
	}
	var errs []error
	if err := os.RemoveAll(oldLogsDir(projDir)); err != nil {
		errs = append(errs, err)
	}
	for _, name := range oldTmpFiles {
		if err := os.Remove(filepath.Join(oldTmpDir(projDir), name)); err != nil && !errors.Is(err, fs.ErrNotExist) {
			errs = append(errs, err)
		}
	}
	if err := os.RemoveAll(oldMarkerDir()); err != nil {
		errs = append(errs, err)
	}
	if len(errs) > 0 {
		return fmt.Errorf("remove paths earlier releases used for Caddy: %w", errors.Join(errs...))
	}
	return nil
}

// OldPathsPresent reports whether any path an earlier release used for Caddy
// is still there, so ./sb install knows RetireOldPaths has work to do.
func OldPathsPresent(projDir string) bool {
	paths := []string{oldLogsDir(projDir), oldMarkerDir()}
	for _, name := range oldTmpFiles {
		paths = append(paths, filepath.Join(oldTmpDir(projDir), name))
	}
	for _, path := range paths {
		if _, err := os.Lstat(path); err == nil {
			return true
		}
	}
	return false
}
