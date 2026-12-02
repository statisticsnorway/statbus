// Package dbsupervise runs PostgreSQL as a child of sb inside the db
// container and takes and restores file-level snapshots of its data
// directory on request, without the container exiting (task a968t2,
// design L8).
//
// Why: an upgrade needs a consistent copy of the data directory before its
// migrations run, and a way back when they fail. A consistent copy needs
// PostgreSQL stopped. If stopping PostgreSQL ended the container, Docker
// would restart it and Kubernetes would replace the pod, so the upgrade
// would race the runtime. Under the supervisor the container keeps running
// while PostgreSQL is stopped; readiness (pg_isready) reports not-ready for
// that window, and the runtime sees nothing else.
//
// rsync is the snapshot and the rollback (fast, incremental); pg_dump stays
// the long-lived export (sb db dump).
package dbsupervise

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

// Snapshot directory names, the same state-by-name scheme as the standalone
// upgrader (cli/internal/upgrade exec.go): a snapshot is complete iff it is
// named Active; Syncing is a partial copy and the incremental base of the
// next snapshot.
const (
	Active  = "pre-upgrade-active"
	Syncing = "pre-upgrade-syncing"
)

// Config is what the supervisor needs to know about its container.
type Config struct {
	Command   []string // starts PostgreSQL in the foreground (start-postgres.sh)
	DataDir   string   // PGDATA
	BackupDir string   // volume holding the snapshots
	Listen    string   // address of the command API, e.g. ":5480"
	Token     string   // bearer token the API requires
	StopWait  time.Duration
}

// Supervisor owns the PostgreSQL child process.
type Supervisor struct {
	cfg Config

	mu       sync.Mutex
	state    string // running, stopped, snapshotting, restoring, exiting
	child    *exec.Cmd
	exited   chan struct{} // closed when the current child exits
	intended bool          // the current child's exit was asked for
	lastErr  string
	exitCode chan int
}

// New validates cfg.
func New(cfg Config) (*Supervisor, error) {
	if len(cfg.Command) == 0 {
		return nil, errors.New("no PostgreSQL command given")
	}
	if cfg.DataDir == "" || cfg.BackupDir == "" {
		return nil, errors.New("PGDATA and the backup directory must be set")
	}
	// No token: PostgreSQL still runs under the supervisor, only the
	// snapshot/restore API stays closed. A site upgraded from a release
	// before the token existed starts its db this way until its next
	// config generate writes DB_SUPERVISOR_TOKEN (then the container is
	// recreated with it). A token that is set must be a real one.
	if cfg.Token != "" && len(cfg.Token) < 16 {
		return nil, errors.New("supervisor token shorter than 16 characters")
	}
	if cfg.StopWait == 0 {
		cfg.StopWait = 120 * time.Second
	}
	return &Supervisor{cfg: cfg, exitCode: make(chan int, 1)}, nil
}

// Run starts PostgreSQL and the command API and returns the exit code the
// container should end with: PostgreSQL's own, when it exits without being
// asked to, or 0 after a forwarded shutdown signal.
func (s *Supervisor) Run(ctx context.Context) int {
	if err := s.resumeRestore(); err != nil {
		log.Printf("supervise: finishing an interrupted restore: %v", err)
		return 1
	}
	if err := s.start(); err != nil {
		log.Printf("supervise: start postgres: %v", err)
		return 1
	}
	srv := &http.Server{Addr: s.cfg.Listen, Handler: s.handler(), ReadHeaderTimeout: 10 * time.Second}
	if s.cfg.Token == "" {
		log.Printf("supervise: DB_SUPERVISOR_TOKEN is not set; snapshot and restore are off until ./sb config generate adds it")
	} else {
		go func() {
			if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
				log.Printf("supervise: command API: %v", err)
			}
		}()
	}
	sigs := make(chan os.Signal, 4)
	// SIGTERM (Kubernetes, docker stop) and SIGINT (Compose stop_signal) both
	// mean: shut PostgreSQL down fast (SIGINT, end sessions, clean
	// checkpoint), so the next start needs no crash recovery (STATBUS-427).
	signal.Notify(sigs, syscall.SIGTERM, syscall.SIGINT)
	select {
	case sig := <-sigs:
		log.Printf("supervise: %v received; fast shutdown of postgres", sig)
		s.mu.Lock()
		s.state = "exiting"
		s.mu.Unlock()
		_ = s.stop()
		_ = srv.Shutdown(context.Background())
		return 0
	case code := <-s.exitCode:
		_ = srv.Shutdown(context.Background())
		return code
	case <-ctx.Done():
		_ = s.stop()
		return 0
	}
}

func (s *Supervisor) start() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	cmd := exec.Command(s.cfg.Command[0], s.cfg.Command[1:]...)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	cmd.Env = os.Environ()
	if err := cmd.Start(); err != nil {
		return err
	}
	exited := make(chan struct{})
	s.child, s.exited, s.intended, s.state = cmd, exited, false, "running"
	go func() {
		err := cmd.Wait()
		s.mu.Lock()
		intended := s.intended
		s.mu.Unlock()
		close(exited)
		if intended {
			return
		}
		code := 1
		var ee *exec.ExitError
		if errors.As(err, &ee) {
			code = ee.ExitCode()
		} else if err == nil {
			code = 0
		}
		log.Printf("supervise: postgres exited on its own (%v); container exits %d", err, code)
		s.exitCode <- code
	}()
	return nil
}

// stop asks PostgreSQL for a fast shutdown and waits for it to exit.
func (s *Supervisor) stop() error {
	s.mu.Lock()
	cmd, exited := s.child, s.exited
	if cmd == nil || exited == nil {
		s.mu.Unlock()
		return nil
	}
	select {
	case <-exited:
		s.mu.Unlock()
		return nil
	default:
	}
	s.intended = true
	s.mu.Unlock()
	if err := cmd.Process.Signal(syscall.SIGINT); err != nil {
		return err
	}
	select {
	case <-exited:
		return nil
	case <-time.After(s.cfg.StopWait):
		return fmt.Errorf("postgres did not stop within %s", s.cfg.StopWait)
	}
}

// Snapshot stops PostgreSQL, copies its data directory into BackupDir/Syncing,
// makes the copy durable, publishes it as BackupDir/Active, and starts
// PostgreSQL again. PostgreSQL is started again even when the copy fails.
func (s *Supervisor) Snapshot() (Result, error) {
	return s.whileStopped("snapshotting", func() (Result, error) {
		active := filepath.Join(s.cfg.BackupDir, Active)
		syncing := filepath.Join(s.cfg.BackupDir, Syncing)
		if _, err := os.Stat(active); err == nil {
			if _, err := os.Stat(syncing); err == nil {
				return Result{}, fmt.Errorf("both %s and %s exist; resolve by hand", Active, Syncing)
			}
			if err := os.Rename(active, syncing); err != nil {
				return Result{}, err
			}
		}
		if err := os.MkdirAll(syncing, 0700); err != nil {
			return Result{}, err
		}
		if err := rsync(s.cfg.DataDir+"/", syncing+"/"); err != nil {
			return Result{}, err
		}
		if out, err := exec.Command("sync").CombinedOutput(); err != nil {
			return Result{}, fmt.Errorf("sync: %v: %s", err, out)
		}
		if err := os.Rename(syncing, active); err != nil {
			return Result{}, err
		}
		return Result{Path: active}, nil
	})
}

// Restore stops PostgreSQL, makes its data directory equal to the Active
// snapshot, and starts PostgreSQL again. Without a complete snapshot it
// refuses and leaves the data directory untouched.
func (s *Supervisor) Restore() (Result, error) {
	active := filepath.Join(s.cfg.BackupDir, Active)
	if info, err := os.Stat(filepath.Join(active, "PG_VERSION")); err != nil || info.IsDir() {
		return Result{}, fmt.Errorf("no complete snapshot at %s: %v", active, err)
	}
	return s.whileStopped("restoring", func() (Result, error) {
		return Result{Path: active}, s.restoreFiles()
	})
}

// RestoringMarker, in the backup volume, means a restore began and has not
// finished: PGDATA may be part old, part snapshot. It is written before the
// copy and removed after it, so a container killed in between (pod
// eviction, node restart) finishes the restore when it starts again,
// before PostgreSQL ever sees the mixed directory.
const RestoringMarker = "restore-in-progress"

func (s *Supervisor) restoreFiles() error {
	active := filepath.Join(s.cfg.BackupDir, Active)
	marker := filepath.Join(s.cfg.BackupDir, RestoringMarker)
	if err := os.WriteFile(marker, []byte(active+"\n"), 0600); err != nil {
		return err
	}
	if err := rsync(active+"/", s.cfg.DataDir+"/"); err != nil {
		return err
	}
	if out, err := exec.Command("sync").CombinedOutput(); err != nil {
		return fmt.Errorf("sync: %v: %s", err, out)
	}
	return os.Remove(marker)
}

// resumeRestore finishes a restore an earlier container did not finish.
func (s *Supervisor) resumeRestore() error {
	if _, err := os.Stat(filepath.Join(s.cfg.BackupDir, RestoringMarker)); err != nil {
		return nil
	}
	log.Printf("supervise: a restore was interrupted; finishing it before PostgreSQL starts")
	return s.restoreFiles()
}

// Result reports a finished snapshot or restore.
type Result struct {
	Path    string `json:"path"`
	Seconds int    `json:"seconds"`
}

func (s *Supervisor) whileStopped(state string, f func() (Result, error)) (Result, error) {
	s.mu.Lock()
	if s.state != "running" {
		cur := s.state
		s.mu.Unlock()
		return Result{}, fmt.Errorf("busy: %s", cur)
	}
	s.state = state
	s.mu.Unlock()
	began := time.Now()
	if err := s.stop(); err != nil {
		s.setState("running")
		return Result{}, fmt.Errorf("stop postgres: %w", err)
	}
	res, err := f()
	res.Seconds = int(time.Since(began).Seconds())
	if serr := s.start(); serr != nil {
		s.setState("stopped")
		return res, errors.Join(err, fmt.Errorf("start postgres: %w", serr))
	}
	if err != nil {
		s.mu.Lock()
		s.lastErr = err.Error()
		s.mu.Unlock()
	}
	return res, err
}

func (s *Supervisor) setState(st string) {
	s.mu.Lock()
	s.state = st
	s.mu.Unlock()
}

// Status is the supervisor's report.
type Status struct {
	State    string `json:"state"`
	Snapshot string `json:"snapshot,omitempty"`
	LastErr  string `json:"last_error,omitempty"`
}

func (s *Supervisor) Status() Status {
	s.mu.Lock()
	defer s.mu.Unlock()
	st := Status{State: s.state, LastErr: s.lastErr}
	if _, err := os.Stat(filepath.Join(s.cfg.BackupDir, Active, "PG_VERSION")); err == nil {
		st.Snapshot = filepath.Join(s.cfg.BackupDir, Active)
	}
	return st
}

func rsync(src, dst string) error {
	cmd := exec.Command("rsync", "-a", "--delete", src, dst)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("rsync %s %s: %v: %s", src, dst, err, strings.TrimSpace(string(out)))
	}
	return nil
}

func (s *Supervisor) handler() http.Handler {
	mux := http.NewServeMux()
	auth := func(h http.HandlerFunc) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			got := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
			if subtle.ConstantTimeCompare([]byte(got), []byte(s.cfg.Token)) != 1 {
				http.Error(w, "unauthorized", http.StatusUnauthorized)
				return
			}
			h(w, r)
		}
	}
	reply := func(w http.ResponseWriter, v any, err error) {
		w.Header().Set("Content-Type", "application/json")
		if err != nil {
			w.WriteHeader(http.StatusConflict)
			_ = json.NewEncoder(w).Encode(map[string]any{"error": err.Error(), "result": v})
			return
		}
		_ = json.NewEncoder(w).Encode(v)
	}
	mux.HandleFunc("GET /status", auth(func(w http.ResponseWriter, r *http.Request) { reply(w, s.Status(), nil) }))
	mux.HandleFunc("POST /snapshot", auth(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.Snapshot()
		reply(w, res, err)
	}))
	mux.HandleFunc("POST /restore", auth(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.Restore()
		reply(w, res, err)
	}))
	return mux
}
