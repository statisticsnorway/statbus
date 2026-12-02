// Package dbsupervise runs PostgreSQL as the child of sb in the db container
// (task a968t2). sb is PID 1: SIGTERM and SIGINT become PostgreSQL's fast
// shutdown (SIGINT), as Compose's stop_signal SIGINT does, and the container
// exits with PostgreSQL's own exit code.
//
// An upgrade stops PostgreSQL by stopping the db service (Compose stop on a
// server; running.db=false on Kubernetes, owner decision 2026-12-02), so
// the supervisor has no hold of its own.
package dbsupervise

import (
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"os/signal"
	"syscall"
	"time"
)

// Config is how the supervisor runs PostgreSQL.
type Config struct {
	Command  []string      // starts PostgreSQL in the foreground (start-postgres.sh)
	StopWait time.Duration // how long a fast shutdown may take
}

// Supervisor runs one PostgreSQL child.
type Supervisor struct{ cfg Config }

// New checks cfg.
func New(cfg Config) (*Supervisor, error) {
	if len(cfg.Command) == 0 {
		return nil, errors.New("no PostgreSQL command given")
	}
	if cfg.StopWait == 0 {
		cfg.StopWait = 120 * time.Second
	}
	return &Supervisor{cfg: cfg}, nil
}

// Run starts PostgreSQL and returns the container's exit code: 0 after a
// shutdown asked for by a signal or ctx, PostgreSQL's own code when it
// exits by itself.
func (s *Supervisor) Run(ctx context.Context) int {
	sigs := make(chan os.Signal, 4)
	signal.Notify(sigs, syscall.SIGTERM, syscall.SIGINT)
	defer signal.Stop(sigs)
	cmd := exec.Command(s.cfg.Command[0], s.cfg.Command[1:]...)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	cmd.Env = os.Environ()
	if err := cmd.Start(); err != nil {
		log.Printf("supervise: start postgres: %v", err)
		return 1
	}
	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()
	select {
	case sig := <-sigs:
		log.Printf("supervise: %v received; fast shutdown of postgres", sig)
		return s.stop(cmd, exited)
	case <-ctx.Done():
		return s.stop(cmd, exited)
	case err := <-exited:
		code := exitCode(err)
		log.Printf("supervise: postgres exited on its own (%v); container exits %d", err, code)
		return code
	}
}

func (s *Supervisor) stop(cmd *exec.Cmd, exited chan error) int {
	if err := cmd.Process.Signal(syscall.SIGINT); err != nil {
		log.Printf("supervise: signal postgres: %v", err)
		return 1
	}
	select {
	case <-exited:
		return 0
	case <-time.After(s.cfg.StopWait):
		log.Printf("supervise: %v", fmt.Errorf("postgres did not stop within %s", s.cfg.StopWait))
		return 1
	}
}

func exitCode(err error) int {
	if err == nil {
		return 0
	}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		return ee.ExitCode()
	}
	return 1
}
