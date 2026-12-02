package dbsupervise

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// A shutdown asked for by Kubernetes or Compose (here ctx) reaches
// PostgreSQL as SIGINT, its fast shutdown, and the container exits 0.
func TestStopGivesPostgresAFastShutdown(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "postgres.sh")
	marker := filepath.Join(dir, "shutdown")
	started := filepath.Join(dir, "started")
	body := "#!/bin/sh\ntrap 'echo clean > " + marker + "; exit 0' INT\ntouch " + started + "\nwhile :; do sleep 0.05; done\n"
	if err := os.WriteFile(script, []byte(body), 0755); err != nil {
		t.Fatal(err)
	}
	s, err := New(Config{Command: []string{script}, StopWait: 5 * time.Second})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan int, 1)
	go func() { done <- s.Run(ctx) }()
	for i := 0; i < 100; i++ {
		if _, err := os.Stat(started); err == nil {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	cancel()
	select {
	case code := <-done:
		if code != 0 {
			t.Fatalf("exit %d, want 0", code)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("supervisor did not stop")
	}
	if b, _ := os.ReadFile(marker); string(b) != "clean\n" {
		t.Fatalf("postgres did not get SIGINT (shutdown marker %q)", b)
	}
}

func TestContainerExitsWithPostgresExitCode(t *testing.T) {
	s, err := New(Config{Command: []string{"sh", "-c", "exit 3"}})
	if err != nil {
		t.Fatal(err)
	}
	if code := s.Run(context.Background()); code != 3 {
		t.Fatalf("exit code %d, want postgres's own 3", code)
	}
}
