// Package maintenance names the one folder StatBus writes for Caddy to serve
// while the database and the app may be down: <projDir>/maintenance, which is
// ~/statbus/maintenance on a server.
//
// Caddy mounts this folder read-only at MountTarget (caddy/docker-compose.yml)
// and serves nothing else from the host besides the static page in
// ops/maintenance. The folder holds exactly:
//
//	active                 the maintenance marker; while it exists Caddy answers
//	                       every page with the maintenance page and HTTP 503
//	upgrade-progress.log   a link to the current run's log, shown live on the
//	                       maintenance page at /upgrade-progress.log
//	logs/                  run logs and support bundles, served at /logs/<name>;
//	                       private because each name has an unguessable part
//	monitor.json           the health reading served at /monitor
//	monitor.status         the one-word verdict next to the reading
//	monitor.critical       present when the reading is critical; Caddy answers
//	                       /monitor with 503 while it exists
//	.gitignore             tracked, so a git checkout creates the folder owned
//	                       by whoever cloned it; it ignores everything else here.
//	                       Outside a checkout (a Kubernetes volume) it is absent
//	                       or inert, and Caddy never serves it: only the routes
//	                       above read from the folder.
//
// Every writer takes its path from the functions here, so the writer, the
// Compose mount and the Caddyfile roots agree on one folder.
package maintenance

import (
	"os"
	"path/filepath"
)

// FolderName is the folder's name under the project directory.
const FolderName = "maintenance"

// MountTarget is where Caddy's container sees the folder (read-only).
const MountTarget = "/statbus-maintenance"

const (
	markerName  = "active"
	liveLogName = "upgrade-progress.log"
	logsName    = "logs"
)

// Dir is <projDir>/maintenance, the folder Caddy serves while the app is down.
func Dir(projDir string) string { return filepath.Join(projDir, FolderName) }

// MarkerPath is the maintenance marker the upgrader writes and removes.
func MarkerPath(projDir string) string { return filepath.Join(Dir(projDir), markerName) }

// MarkerContainerPath is the marker as Caddy's @maintenance matcher sees it.
func MarkerContainerPath() string { return MountTarget + "/" + markerName }

// LiveLogLinkPath is the link the maintenance page reads as
// /upgrade-progress.log. It points at logs/<current run log>, relative, so it
// resolves both on the host and inside Caddy's container.
func LiveLogLinkPath(projDir string) string { return filepath.Join(Dir(projDir), liveLogName) }

// LogsName is the logs folder's name inside the folder, used for the live
// log link's relative target.
const LogsName = logsName

// LogsDir holds run logs and support bundles, one file per run, served at
// /logs/<name>.
func LogsDir(projDir string) string { return filepath.Join(Dir(projDir), logsName) }

// Paths used by releases before this folder existed. Only MoveIntoFolder and
// RetireOldPaths read them: the upgrade that introduces the folder moves what
// is there and then removes them.
func oldMarkerDir() string             { return filepath.Join(os.Getenv("HOME"), "statbus-maintenance") }
func oldTmpDir(projDir string) string  { return filepath.Join(projDir, "tmp") }
func oldLogsDir(projDir string) string { return filepath.Join(oldTmpDir(projDir), logsName) }

// oldTmpFiles are the single files earlier releases kept in tmp/ for Caddy.
var oldTmpFiles = []string{liveLogName, "monitor.json", "monitor.status", "monitor.critical"}

// readingName is the health reading served at /monitor; readingFiles are the
// reading with its companions, monitor.json last because its presence marks a
// complete reading (the names monitor.WriteReading writes).
const readingName = "monitor.json"

var readingFiles = []string{"monitor.status", "monitor.critical", readingName}

// OldMarkerPath is the marker earlier releases wrote. Turning maintenance off
// removes it too, so a rollback to such a release, whose Caddy still reads
// it, leaves maintenance.
func OldMarkerPath() string { return filepath.Join(oldMarkerDir(), markerName) }
