package dbsupervise

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// fakePostgres stands in for start-postgres.sh: it writes its PID, runs
// until SIGINT, and leaves a marker on clean shutdown, like postgres's fast
// shutdown checkpoint.
const fakePostgres = `#!/bin/sh
echo $$ > "$DATA/pid"
trap 'echo clean > "$DATA/shutdown"; exit 0' INT
while :; do sleep 0.05; done
`

func TestSnapshotAndRestoreKeepTheContainerRunning(t *testing.T) {
	if _, err := exec.LookPath("rsync"); err != nil {
		t.Skip("rsync not installed")
	}
	dir := t.TempDir()
	data, backup := filepath.Join(dir, "data"), filepath.Join(dir, "backup")
	for _, d := range []string{data, backup} {
		if err := os.MkdirAll(d, 0700); err != nil {
			t.Fatal(err)
		}
	}
	script := filepath.Join(dir, "postgres.sh")
	if err := os.WriteFile(script, []byte(fakePostgres), 0755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("DATA", data)
	write := func(name, content string) {
		if err := os.WriteFile(filepath.Join(data, name), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write("PG_VERSION", "18\n")
	write("table", "before upgrade\n")

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := ln.Addr().String()
	ln.Close()
	token := "0123456789abcdef0123"
	s, err := New(Config{Command: []string{script}, DataDir: data, BackupDir: backup, Listen: addr, Token: token, StopWait: 5 * time.Second})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan int, 1)
	go func() { done <- s.Run(ctx) }()

	call := func(method, path, tok string) (int, map[string]any) {
		t.Helper()
		var resp *http.Response
		for i := 0; i < 50; i++ {
			req, _ := http.NewRequest(method, "http://"+addr+path, nil)
			req.Header.Set("Authorization", "Bearer "+tok)
			resp, err = http.DefaultClient.Do(req)
			if err == nil {
				break
			}
			time.Sleep(50 * time.Millisecond)
		}
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var body map[string]any
		_ = json.NewDecoder(resp.Body).Decode(&body)
		return resp.StatusCode, body
	}
	pid := func() int {
		t.Helper()
		for i := 0; i < 50; i++ {
			b, err := os.ReadFile(filepath.Join(data, "pid"))
			if n, cerr := strconv.Atoi(strings.TrimSpace(string(b))); err == nil && cerr == nil {
				// Consumed, so the next call waits for the next start.
				_ = os.Remove(filepath.Join(data, "pid"))
				return n
			}
			time.Sleep(50 * time.Millisecond)
		}
		t.Fatal("no pid")
		return 0
	}

	if code, _ := call("GET", "/status", "wrong-token-xxxxxxxx"); code != http.StatusUnauthorized {
		t.Fatalf("wrong token: %d", code)
	}
	if code, body := call("POST", "/restore", token); code != http.StatusConflict {
		t.Fatalf("restore without snapshot must refuse, got %d %v", code, body)
	}
	first := pid()

	if code, body := call("POST", "/snapshot", token); code != 200 || body["path"] != filepath.Join(backup, Active) {
		t.Fatalf("snapshot: %d %v", code, body)
	}
	if b, _ := os.ReadFile(filepath.Join(data, "shutdown")); string(b) != "clean\n" {
		t.Fatal("postgres was not given a fast shutdown before the snapshot")
	}
	if b, _ := os.ReadFile(filepath.Join(backup, Active, "table")); string(b) != "before upgrade\n" {
		t.Fatalf("snapshot content %q", b)
	}
	second := pid()
	if second == first {
		t.Fatal("postgres was not started again after the snapshot")
	}

	write("table", "half-migrated\n")
	write("new-file", "from failed migration\n")
	if code, body := call("POST", "/restore", token); code != 200 {
		t.Fatalf("restore: %d %v", code, body)
	}
	if b, _ := os.ReadFile(filepath.Join(data, "table")); string(b) != "before upgrade\n" {
		t.Fatalf("restored content %q", b)
	}
	if _, err := os.Stat(filepath.Join(data, "new-file")); !os.IsNotExist(err) {
		t.Fatal("restore kept a file the snapshot does not have")
	}
	if code, body := call("GET", "/status", token); code != 200 || body["state"] != "running" || body["snapshot"] == "" {
		t.Fatalf("status after restore: %d %v", code, body)
	}
	if pid() == second {
		t.Fatal("postgres was not started again after the restore")
	}

	cancel()
	select {
	case code := <-done:
		if code != 0 {
			t.Fatalf("exit %d", code)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("supervisor did not stop")
	}
}

func TestContainerExitsWithPostgresExitCode(t *testing.T) {
	dir := t.TempDir()
	s, err := New(Config{Command: []string{"sh", "-c", "exit 3"}, DataDir: dir, BackupDir: dir, Listen: "127.0.0.1:0", Token: "0123456789abcdef"})
	if err != nil {
		t.Fatal(err)
	}
	if code := s.Run(context.Background()); code != 3 {
		t.Fatalf("exit code %d, want postgres's own 3", code)
	}
}

// A container killed during a restore finishes it when it starts again,
// before PostgreSQL sees a directory that is part old, part snapshot.
func TestInterruptedRestoreIsFinishedBeforePostgresStarts(t *testing.T) {
	if _, err := exec.LookPath("rsync"); err != nil {
		t.Skip("rsync not installed")
	}
	dir := t.TempDir()
	data, backup := filepath.Join(dir, "data"), filepath.Join(dir, "backup")
	active := filepath.Join(backup, Active)
	for _, d := range []string{data, active} {
		if err := os.MkdirAll(d, 0700); err != nil {
			t.Fatal(err)
		}
	}
	for path, content := range map[string]string{
		filepath.Join(active, "PG_VERSION"):    "18\n",
		filepath.Join(active, "table"):         "snapshot\n",
		filepath.Join(data, "PG_VERSION"):      "18\n",
		filepath.Join(data, "table"):           "half restored\n",
		filepath.Join(data, "extra"):           "from the failed upgrade\n",
		filepath.Join(backup, RestoringMarker): active + "\n",
	} {
		if err := os.WriteFile(path, []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	// "postgres" reports what it finds at start, then exits.
	seen := filepath.Join(dir, "seen")
	s, err := New(Config{Command: []string{"sh", "-c", "cat " + filepath.Join(data, "table") + " > " + seen + "; ls " + data + " >> " + seen}, DataDir: data, BackupDir: backup, Listen: "127.0.0.1:0", Token: "0123456789abcdef"})
	if err != nil {
		t.Fatal(err)
	}
	if code := s.Run(context.Background()); code != 0 {
		t.Fatalf("exit %d", code)
	}
	got, _ := os.ReadFile(seen)
	if string(got) != "snapshot\nPG_VERSION\ntable\n" {
		t.Fatalf("postgres started on:\n%s", got)
	}
	if _, err := os.Stat(filepath.Join(backup, RestoringMarker)); !os.IsNotExist(err) {
		t.Fatal("restore marker left behind")
	}
}

// A site whose .env predates DB_SUPERVISOR_TOKEN still starts PostgreSQL;
// only the API stays closed. A short token is refused.
func TestStartsWithoutTokenAndRefusesAShortOne(t *testing.T) {
	dir := t.TempDir()
	s, err := New(Config{Command: []string{"sh", "-c", "exit 0"}, DataDir: dir, BackupDir: dir, Listen: "127.0.0.1:0"})
	if err != nil {
		t.Fatalf("no token must be allowed: %v", err)
	}
	if code := s.Run(context.Background()); code != 0 {
		t.Fatalf("postgres did not run: exit %d", code)
	}
	if _, err := New(Config{Command: []string{"true"}, DataDir: dir, BackupDir: dir, Token: "short"}); err == nil {
		t.Fatal("a short token was accepted")
	}
}
