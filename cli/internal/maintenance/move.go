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
//   - the live log link is made in the folder with the same relative target,
//     and mirrored into EarlierFolder for that Caddy (see EarlierFolder).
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
	oldLink := filepath.Join(oldTmpDir(projDir), liveLogName)
	if target, err := os.Readlink(oldLink); err == nil {
		if _, statErr := os.Lstat(LiveLogLinkPath(projDir)); errors.Is(statErr, fs.ErrNotExist) {
			if err := os.Symlink(target, LiveLogLinkPath(projDir)); err != nil {
				return fmt.Errorf("link %s: %w", LiveLogLinkPath(projDir), err)
			}
		}
		if rel, ok := strings.CutPrefix(target, logsName+string(os.PathSeparator)); ok {
			if err := MirrorLiveLog(projDir, rel); err != nil {
				return err
			}
		}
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

// EarlierFolder is ~/statbus-maintenance while it still exists, else "".
//
// It exists only during the upgrade that introduces the maintenance folder.
// Then the running Caddy still has the earlier release's mounts, so its
// /statbus-maintenance is this folder, while the Caddyfile this release
// generates already reads the live log, the run logs and the health reading
// from /statbus-maintenance. Whenever that Caddy starts again before the
// upgrade recreates it, it reads the new Caddyfile with the old mount. So while
// this folder exists, the writers also put the live log link, its run log and
// the health reading here (MirrorLiveLog, monitor's cache writer).
// RetireOldPaths removes the folder, and with it this second copy.
func EarlierFolder() string {
	if info, err := os.Stat(oldMarkerDir()); err == nil && info.IsDir() {
		return oldMarkerDir()
	}
	return ""
}

// MirrorLiveLog puts the run log logs/<relPath> and the live log link into
// EarlierFolder, while it exists. The run log is hard-linked, so lines
// appended under the folder's name show here too.
func MirrorLiveLog(projDir, relPath string) error {
	earlier := EarlierFolder()
	if earlier == "" || relPath == "" {
		return nil
	}
	if err := os.MkdirAll(filepath.Join(earlier, logsName), 0o755); err != nil {
		return fmt.Errorf("create %s: %w", filepath.Join(earlier, logsName), err)
	}
	to := filepath.Join(earlier, logsName, relPath)
	if _, err := os.Lstat(to); errors.Is(err, fs.ErrNotExist) {
		if err := os.Link(filepath.Join(LogsDir(projDir), relPath), to); err != nil {
			return fmt.Errorf("link run log into %s: %w", to, err)
		}
	}
	link := filepath.Join(earlier, liveLogName)
	_ = os.Remove(link) // replaced just below; a missing link is fine
	if err := os.Symlink(filepath.Join(logsName, relPath), link); err != nil {
		return fmt.Errorf("link %s: %w", link, err)
	}
	return nil
}
