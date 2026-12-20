package upgrade

import (
	"crypto/rand"
	"encoding/base32"
	"errors"
	"fmt"
	"github.com/statisticsnorway/statbus/cli/internal/maintenance"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// ProgressLog writes timestamped progress to a per-run log file.
//
// Every log is <projDir>/tmp/logs/<RowLogName>, one file per public.upgrade
// row (ac9968). The basename is stored on public.upgrade.log_relative_file_path
// so the admin UI links /logs/<name> and every later run for the row, by the
// upgrade service or ./sb install, appends to the same file. An ./sb install
// run with no row writes a file with id 0, whose basename is stored in
// public.system_info under install_last_log_relative_file_path.
//
// The symlink <projDir>/tmp/upgrade-progress.log points at the active upgrade
// log, which Caddy serves at the fixed public address /upgrade-progress.log
// for the maintenance page. That log is public by design: during an upgrade
// the database and the app are down, so nobody can log in, and the people
// waiting on the site must still see what the upgrade is doing. Earlier logs
// are private: their /logs/ names carry an unguessable random part.
type ProgressLog struct {
	projDir string
	relPath string
	absPath string
	file    *os.File

	// mu guards file, relPath and absPath: ./sb install moves its log into the
	// row's log (AdoptInto, RenameTo) while its stdout tee keeps writing.
	mu sync.Mutex

	// lastAdvanceAt is the UnixNano of the most recent pipeline ADVANCE,
	// for the #3 progress-gated watchdog (plan upgrade-resume-structural-whole.md).
	// Bumped by (a) Write (every step boundary) and (b) the PrefixWriter onLine
	// callback (every subprocess output line) threaded through runCommandToLog.
	// The applyNewSbUpgrading WATCHDOG=1 ticker reads sinceLastAdvance() and pings
	// systemd ONLY IF the pipeline advanced within stallThreshold — so a HUNG
	// step (no advance) stops the pings and WatchdogSec fires (bounded), while
	// an advancing step survives. atomic: the ticker goroutine reads while
	// Write / PrefixWriter goroutines bump. Concurrency-safe even on a nil
	// *ProgressLog's zero value is avoided by always constructing via the
	// helpers below, which seed it to "now".
	lastAdvanceAt atomic.Int64

	// deferGating, when true, makes shouldPingWatchdog return true regardless of
	// sinceLastAdvance — used ONLY around the migrate / recreate-database
	// runCommandToLog calls (plan upgrade-resume-structural-whole.md piece #3,
	// "defer gating during the migrate step"). A single legitimate SQL statement
	// (CREATE INDEX on a large table) emits NO output for minutes, so output-
	// gating can't tell it from a hang. But that step is ALREADY hard-bounded by
	// its OWN runCommandToLog timeout (boot 5 min / resume 30 min), and #7
	// (cumulative-activating > 30 min) catches a restart LOOP. So during that
	// step we keep pinging the watchdog (no systemd kill at WatchdogSec=120 s
	// mid-legit-long-migration) — an EXPLICIT BOUNDED defer, NOT the task-#37
	// blind-UNbounded ping. (The host-side SIGKILL does NOT cleanly roll back the
	// in-container psql backend — docker-exec doesn't forward the signal; that
	// orphan is bounded here by the LOOP cap and cleaned by task #14.) atomic:
	// set/cleared on the main goroutine, read by the ticker goroutine.
	deferGating atomic.Bool
}

// LogsDir is the folder of run logs and their support bundles, defined at
// maintenance.LogsDir: one file per upgrade row, named by RowLogName, served
// by Caddy at /logs/<name>. The name is the access control: its random part
// cannot be guessed, so a log is public to whoever was given its link.
func LogsDir(projDir string) string { return maintenance.LogsDir(projDir) }

func upgradeLogsDir(projDir string) string { return LogsDir(projDir) }

func installLogsDir(projDir string) string { return LogsDir(projDir) }

// UpgradeLogAbsPath returns the absolute path on disk for a given per-upgrade
// log basename (the value stored on public.upgrade.log_relative_file_path).
// Returns "" when relPath is empty so callers can short-circuit.
func UpgradeLogAbsPath(projDir, relPath string) string {
	if relPath == "" {
		return ""
	}
	return filepath.Join(upgradeLogsDir(projDir), relPath)
}

// InstallLogAbsPath returns the absolute path on disk for a given install-log
// basename (the value stored in public.system_info.install_last_log_relative_file_path).
// Returns "" when relPath is empty so callers can short-circuit.
func InstallLogAbsPath(projDir, relPath string) string {
	if relPath == "" {
		return ""
	}
	return filepath.Join(installLogsDir(projDir), relPath)
}

func sanitizeVersion(version string) string {
	return strings.Map(func(r rune) rune {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '.' || r == '-' {
			return r
		}
		return '_'
	}, version)
}

// logTokenEncoding writes a log name's random part: lowercase base32 without
// padding, so 10 random bytes (80 bits) give exactly 16 characters.
var logTokenEncoding = base32.NewEncoding("abcdefghijklmnopqrstuvwxyz234567").WithPadding(base32.NoPadding)

// NewLogToken returns the random part of a log name: 80 bits from crypto/rand
// in 16 lowercase base32 characters. It is what makes a /logs/ URL unguessable.
func NewLogToken() string {
	var b [10]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(fmt.Sprintf("crypto/rand failed: %v", err)) // the OS random source is gone; no safe name exists
	}
	return logTokenEncoding.EncodeToString(b[:])
}

// rowLogNameRE matches a name made by RowLogName: UTC time, row id (0 when
// the run had no row), version, 16-character token.
var rowLogNameRE = regexp.MustCompile(`^(\d{8}T\d{6}Z)-(\d+)-(.+)-([a-z2-7]{16})\.log$`)

// RowLogName names an upgrade row's log file (ac9968), e.g.
// 20261203T113000Z-712-v2026.12.2-rc.05-q7k2m9x4w1p8d3n6.log. The leading UTC
// time sorts the files by time in a plain ls; the id and version tell an
// operator which upgrade it is; the token makes the served URL unguessable.
func RowLogName(startTime time.Time, id int64, version, token string) string {
	return fmt.Sprintf("%s-%d-%s-%s.log",
		startTime.UTC().Format("20060102T150405Z"),
		id,
		sanitizeVersion(version),
		token,
	)
}

// IsRowLogName reports whether name is in the RowLogName form, so it lives in
// tmp/logs rather than in a directory of an earlier release.
func IsRowLogName(name string) bool {
	return rowLogNameRE.MatchString(name)
}

// BuildLogRelPath returns a fresh per-upgrade log basename for row id, with a
// new random token. The value is what gets stored on
// public.upgrade.log_relative_file_path.
func BuildLogRelPath(id int64, version string, startTime time.Time) string {
	return RowLogName(startTime, id, version, NewLogToken())
}

// writeLegend starts a new log file with the key to its line prefixes, so
// every log is self-describing. Best-effort: a write failure leaves an
// incomplete legend, not a broken upgrade.
func writeLegend(f *os.File) {
	_, _ = fmt.Fprintf(f, "# Statbus upgrade log v1\n")
	_, _ = fmt.Fprintf(f, "# M <time> content               main service narration\n")
	_, _ = fmt.Fprintf(f, "# O <name> <time> content        child stdout  (name: migrate, docker-compose, git, rsync)\n")
	_, _ = fmt.Fprintf(f, "# E <name> <time> content        child stderr\n")
	_, _ = fmt.Fprintf(f, "# ---\n")
}

// writeRunHeader marks where one program's run begins in a row's log. The
// upgrade service and ./sb install both write to the same file for a row
// (ac9968), each run after the last, so each run states when it began, which
// process it is and the command it was started with.
func writeRunHeader(f *os.File) {
	_, _ = fmt.Fprintf(f, "# === run %s pid %d: %s\n",
		time.Now().UTC().Format(time.RFC3339), os.Getpid(), strings.Join(os.Args, " "))
}

func progressLogWithFile(projDir, relPath, absPath string, f *os.File) *ProgressLog {
	writeLegend(f)
	writeRunHeader(f)
	return &ProgressLog{projDir: projDir, relPath: relPath, absPath: absPath, file: f}
}

// createProgressLogFile creates relPath exclusively. A collision means the
// same token was drawn twice, so it draws a new name rather than truncate
// another run's evidence.
func createProgressLogFile(projDir string, id int64, version string, startTime time.Time) *ProgressLog {
	dir := LogsDir(projDir)
	_ = os.MkdirAll(dir, 0755) // best-effort; the exclusive OpenFile below surfaces any real failure
	for {
		relPath := RowLogName(startTime, id, version, NewLogToken())
		absPath := filepath.Join(dir, relPath)
		f, err := os.OpenFile(absPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0644)
		if err == nil {
			return progressLogWithFile(projDir, relPath, absPath, f)
		}
		if errors.Is(err, os.ErrExist) {
			continue
		}
		fmt.Fprintf(os.Stderr, "Warning: cannot create progress log %s: %v\n", absPath, err)
		return &ProgressLog{projDir: projDir, relPath: relPath, absPath: absPath}
	}
}

// NewUpgradeLog creates a new log for upgrade row id under tmp/logs/. Use
// RelPath() to get the value to persist on public.upgrade.log_relative_file_path.
// A row that already has a log appends to it with AppendProgressLog instead.
func NewUpgradeLog(projDir string, id int64, version string, startTime time.Time) *ProgressLog {
	p := createProgressLogFile(projDir, id, version, startTime)
	refreshLiveLogLink(projDir, p.relPath)
	return p
}

// NewInstallLog creates the log of an ./sb install run that has no upgrade
// row (id 0 in its name). Its basename is persisted via
// public.system_info.install_last_log_relative_file_path on successful
// completion.
func NewInstallLog(projDir string, version string, startTime time.Time) *ProgressLog {
	return createProgressLogFile(projDir, 0, version, startTime)
}

// AppendProgressLog opens a row's existing log in append mode and marks the
// start of this run in it. The upgrade service and ./sb install use it so
// every run for one row lands in one file. Returns nil if the file cannot be
// opened; callers then create a new log.
func AppendProgressLog(projDir, relPath string) *ProgressLog {
	if relPath == "" {
		return nil
	}
	absPath := filepath.Join(upgradeLogsDir(projDir), relPath)
	if _, err := os.Stat(absPath); err != nil {
		return nil
	}
	f, err := os.OpenFile(absPath, os.O_APPEND|os.O_WRONLY, 0644)
	if err != nil {
		return nil
	}
	writeRunHeader(f)
	refreshLiveLogLink(projDir, relPath)
	return &ProgressLog{projDir: projDir, relPath: relPath, absPath: absPath, file: f}
}

// refreshLiveLogLink points the live log link (maintenance.LiveLogLinkPath),
// which the maintenance page reads at /upgrade-progress.log, at the currently
// active row log, and mirrors it for a Caddy that still has the earlier
// release's mounts (maintenance.MirrorLiveLog). Best-effort: link errors are
// non-fatal.
func refreshLiveLogLink(projDir, relPath string) {
	linkPath := maintenance.LiveLogLinkPath(projDir)
	_ = os.Remove(linkPath)                                                // best-effort, see doc comment above
	_ = os.Symlink(filepath.Join(maintenance.LogsName, relPath), linkPath) // best-effort, see doc comment above
	_ = maintenance.MirrorLiveLog(projDir, relPath)                        // best-effort, see doc comment above
}

// RelPath returns the basename of the log file — the value stored on
// public.upgrade.log_relative_file_path.
func (p *ProgressLog) RelPath() string {
	if p == nil {
		return ""
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.relPath
}

// AbsPath returns the absolute path to the log file on disk.
func (p *ProgressLog) AbsPath() string {
	if p == nil {
		return ""
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.absPath
}

// File returns the underlying log file writer for use by child-process prefix
// writers. Returns io.Discard when the log is nil or already closed.
func (p *ProgressLog) File() io.Writer {
	if p != nil && p.file != nil {
		return progressLogWriter{p}
	}
	return io.Discard
}

// progressLogWriter writes to whichever file the log has now, so output keeps
// reaching the log when ./sb install moves it into the row's log.
type progressLogWriter struct{ p *ProgressLog }

func (w progressLogWriter) Write(b []byte) (int, error) {
	w.p.mu.Lock()
	defer w.p.mu.Unlock()
	if w.p.file == nil {
		return len(b), nil
	}
	return w.p.file.Write(b)
}

// HOW TO WRITE A LINE HERE (STATBUS-318 — the standing rule for this log).
//
// THIS LOG IS THE PRODUCT for the person watching an upgrade. It is the only
// thing they can see while their statistical register is offline, and they will
// judge whether the system is healthy by whether its story makes sense. Every
// line obeys one principle:
//
//	HIGH LEVEL FIRST, CLEARLY — what is happening, in the words an operator
//	thinks in — THEN THE EXACT DETAIL for precision. Never only one of the two.
//
// The failures this rule exists to prevent, all found by the first human canary
// reading a real upgrade (Norway, rc.17):
//   - The parenthetical carries the meaning: "Engaging read-only upgrade window
//     (external writes blocked...)". If the aside is the message, promote it.
//   - The author's vocabulary leaks: goroutines, contexts, connection objects.
//     Describe what the machinery DOES ("the part that hears new-release
//     announcements"), not what it is called in the source.
//   - Two adjacent lines neither of which is the headline, so the reader cannot
//     tell what distinguishes them or why both exist. Write one plain statement
//     and indent its details beneath it.
//   - A phase that starts and never visibly ends, so completion is
//     indistinguishable from abandonment. If you announce a beginning, announce
//     the end.
//   - A message whose story is wrong on the path it usually runs. A log that
//     accuses itself of crashing during normal operation teaches its reader to
//     distrust it, and then it says nothing on the day something really breaks.
//
// Write appends a timestamped line in `M HH:MM:SS content` format AND
// emits the unified heartbeat (sd_notify WATCHDOG=1 + mtime touch on
// tmp/upgrade-service-heartbeat). See watchdog.go for the rationale.
//
// Single signal path: one Write call fires all three liveness signals
// (journal / heartbeat file / systemd watchdog). No drift between them,
// no way for one to tick while another is silent. If Write isn't called,
// progress didn't happen and systemd notices within WatchdogSec.
func (p *ProgressLog) Write(format string, args ...interface{}) {
	msg := fmt.Sprintf(format, args...)
	line := fmt.Sprintf("M %s %s\n", time.Now().Format("15:04:05"), msg)

	fmt.Print(line)

	if p != nil {
		p.mu.Lock()
		if p.file != nil {
			// Best-effort: stdout (above) is the primary channel; the file is
			// the secondary on-disk narrative. A disk write failure here must
			// not abort the upgrade the log is narrating.
			_, _ = p.file.WriteString(line)
			_ = p.file.Sync()
		}
		p.mu.Unlock()
	}

	// Heartbeat. Nil ProgressLog still fires sd_notify + file touch
	// because the signal is about the service, not the log — but we
	// need projDir from somewhere. Skip when p is nil (one-shot/test
	// paths that don't wire a log); main-loop liveness is handled by
	// its own emitHeartbeat calls.
	if p != nil {
		emitHeartbeat(p.projDir)
		// (a) step-boundary advance for the #3 progress-gated watchdog.
		p.bump()
	}
}

// bump records "the pipeline just advanced" — sets lastAdvanceAt to now.
// Nil-safe. Called from Write (step boundaries) and from the PrefixWriter
// onLine callback (subprocess output lines) threaded through runCommandToLog.
func (p *ProgressLog) bump() {
	if p == nil {
		return
	}
	p.lastAdvanceAt.Store(time.Now().UnixNano())
}

// sinceLastAdvance returns how long since the last bump. A never-bumped log
// (zero value) reports a large duration so a caller that forgot to seed it
// reads as "stalled" rather than "just advanced" (fail-safe: the #3 ticker
// would stop pinging rather than blind-ping). Nil-safe.
func (p *ProgressLog) sinceLastAdvance() time.Duration {
	if p == nil {
		return 0 // nil log ⇒ no pipeline to watch; treat as "fresh" (ticker no-op path)
	}
	last := p.lastAdvanceAt.Load()
	if last == 0 {
		return time.Duration(1<<62 - 1) // effectively "forever stale"
	}
	return time.Since(time.Unix(0, last))
}

// setLastAdvanceForTest forces lastAdvanceAt to a specific time. Test-only
// seam to exercise the stalled path without real sleeps.
func (p *ProgressLog) setLastAdvanceForTest(t time.Time) {
	p.lastAdvanceAt.Store(t.UnixNano())
}

// setDeferGating toggles the "defer watchdog gating" mode (see the deferGating
// field doc). Set true around the migrate / recreate-database runCommandToLog
// calls, cleared after. Nil-safe.
func (p *ProgressLog) setDeferGating(v bool) {
	if p == nil {
		return
	}
	p.deferGating.Store(v)
}

// shouldPingWatchdog is the #3 progress-gated decision the applyNewSbUpgrading
// WATCHDOG=1 ticker consults each tick: ping IFF the pipeline advanced within
// stallThreshold, OR gating is deferred (the migrate/recreate step, bounded by
// its own timeout). A stalled, non-deferred step → no ping → WatchdogSec fires
// (the hung step is caught, bounded). Nil-safe (nil log ⇒ no pipeline to
// watch ⇒ ping, the prior unconditional behaviour for non-tracked callers).
func (p *ProgressLog) shouldPingWatchdog(stallThreshold time.Duration) bool {
	if p == nil {
		return true
	}
	if p.deferGating.Load() {
		return true
	}
	return p.sinceLastAdvance() < stallThreshold
}

// Close closes the log file.
func (p *ProgressLog) Close() {
	if p == nil {
		return
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.file != nil {
		_ = p.file.Close() // best-effort; nothing further writes to this log after Close
		p.file = nil
	}
}
