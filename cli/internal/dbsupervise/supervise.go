// Package dbsupervise runs PostgreSQL as a child of sb inside the db
// container, and stops it on request without the container exiting (task
// a968t2, design L8).
//
// Why: an upgrade needs a consistent copy of the data directory before its
// migrations run, and a way back when they fail. A consistent copy needs
// PostgreSQL stopped. If stopping PostgreSQL ended the container, Docker
// would restart it and Kubernetes would replace the pod, so the upgrade
// would race the runtime. Under the supervisor the container keeps running
// while PostgreSQL is stopped; readiness (pg_isready) reports not-ready for
// that window, and the runtime sees nothing else.
//
// The request is a file, not an API: the upgrader (the host's sb on a
// server, the upgrader pod on Kubernetes) mounts the same backup volume and
// creates HoldFile there. The supervisor stops PostgreSQL and writes
// HeldFile; from then on the upgrader owns the data directory and copies
// it as it does on a server. Removing HoldFile starts PostgreSQL again. The
// hold lives on the volume, so it survives a container or pod restart: a
// db container that starts while it is set waits instead of opening a data
// directory the upgrader is in the middle of restoring.
package dbsupervise

import (
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

const (
	// HoldFile, in the backup volume, asks the supervisor to keep
	// PostgreSQL stopped. Its content is a one-line reason for the log.
	HoldFile = "hold"
	// HeldFile, in the backup volume, is the supervisor's answer: PostgreSQL
	// is stopped and stays stopped until HoldFile is removed. Removed by the
	// supervisor when it starts PostgreSQL again.
	HeldFile = "held"
)

// Config is what the supervisor needs to know about its container.
type Config struct {
	Command   []string // starts PostgreSQL in the foreground (start-postgres.sh)
	BackupDir string   // volume shared with the upgrader, holding HoldFile
	StopWait  time.Duration
	Poll      time.Duration // how often HoldFile is looked at
}

// Supervisor owns the PostgreSQL child process.
type Supervisor struct {
	cfg Config

	mu       sync.Mutex
	child    *exec.Cmd
	exited   chan struct{} // closed when the current child exits
	intended bool          // the current child's exit was asked for
	exitCode chan int
}

// New validates cfg.
func New(cfg Config) (*Supervisor, error) {
	if len(cfg.Command) == 0 {
		return nil, errors.New("no PostgreSQL command given")
	}
	if cfg.BackupDir == "" {
		return nil, errors.New("the backup directory must be set")
	}
	if cfg.StopWait == 0 {
		cfg.StopWait = 120 * time.Second
	}
	if cfg.Poll == 0 {
		cfg.Poll = time.Second
	}
	return &Supervisor{cfg: cfg, exitCode: make(chan int, 1)}, nil
}

func (s *Supervisor) holdRequested() bool {
	_, err := os.Stat(filepath.Join(s.cfg.BackupDir, HoldFile))
	return err == nil
}

func (s *Supervisor) running() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.exited == nil {
		return false
	}
	select {
	case <-s.exited:
		return false
	default:
		return true
	}
}

// Run starts PostgreSQL (unless a hold is set) and follows HoldFile until a
// signal arrives. It returns the exit code the container should end with:
// PostgreSQL's own, when it exits without being asked to, or 0 after a
// forwarded shutdown signal.
func (s *Supervisor) Run(ctx context.Context) int {
	sigs := make(chan os.Signal, 4)
	// SIGTERM (Kubernetes, docker stop) and SIGINT (Compose stop_signal) both
	// mean: shut PostgreSQL down fast (SIGINT, end sessions, clean
	// checkpoint), so the next start needs no crash recovery (STATBUS-427).
	signal.Notify(sigs, syscall.SIGTERM, syscall.SIGINT)
	defer signal.Stop(sigs)
	tick := time.NewTicker(s.cfg.Poll)
	defer tick.Stop()
	for {
		if err := s.follow(); err != nil {
			log.Printf("supervise: %v", err)
			return 1
		}
		select {
		case sig := <-sigs:
			log.Printf("supervise: %v received; fast shutdown of postgres", sig)
			_ = s.stop()
			return 0
		case code := <-s.exitCode:
			return code
		case <-ctx.Done():
			_ = s.stop()
			return 0
		case <-tick.C:
		}
	}
}

// follow brings PostgreSQL to the state HoldFile asks for.
func (s *Supervisor) follow() error {
	held := filepath.Join(s.cfg.BackupDir, HeldFile)
	switch hold, run := s.holdRequested(), s.running(); {
	case hold && run:
		reason, _ := os.ReadFile(filepath.Join(s.cfg.BackupDir, HoldFile))
		log.Printf("supervise: hold requested (%s); stopping postgres", trim(reason))
		if err := s.stop(); err != nil {
			return fmt.Errorf("stop postgres for the hold: %w", err)
		}
		return writeDurable(held, "postgres stopped\n")
	case hold && !run:
		if _, err := os.Stat(held); err != nil {
			log.Printf("supervise: hold set at start; postgres stays stopped until it is removed")
			return writeDurable(held, "postgres stopped\n")
		}
	case !hold && !run:
		if err := os.Remove(held); err != nil && !os.IsNotExist(err) {
			return err
		}
		log.Printf("supervise: starting postgres")
		return s.start()
	}
	return nil
}

func trim(b []byte) string {
	for len(b) > 0 && (b[len(b)-1] == '\n' || b[len(b)-1] == ' ') {
		b = b[:len(b)-1]
	}
	return string(b)
}

// writeDurable writes path and fsyncs it and its directory, so the upgrader
// on another node-local mount sees a complete file.
func writeDurable(path, content string) error {
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	if _, err := f.WriteString(content); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	d, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Sync()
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
	s.child, s.exited, s.intended = cmd, exited, false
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
