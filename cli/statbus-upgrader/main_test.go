package main

import (
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/supervisor"
)

// With UPGRADER_TEST_UNIT set, the test binary is the unit's program: it
// says READY=1 and keeps the watchdog fed until it is stopped.
func TestMain(m *testing.M) {
	if os.Getenv("UPGRADER_TEST_UNIT") != "" {
		for {
			if c, err := net.Dial("unixgram", os.Getenv("NOTIFY_SOCKET")); err == nil {
				_, _ = c.Write([]byte("READY=1\nWATCHDOG=1"))
				_ = c.Close()
			}
			_, _ = os.Stdout.WriteString("unit alive\n")
			time.Sleep(200 * time.Millisecond)
		}
	}
	os.Exit(m.Run())
}

// The image's wiring end to end: the supervisor starts the enabled unit
// when it starts, answers on its control socket, and SIGTERM stops the unit
// and ends the supervisor.
func TestSupervisorProcess(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "su")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	prog := filepath.Join(dir, "statbus-upgrader")
	if out, err := exec.Command("go", "build", "-o", prog, ".").CombinedOutput(); err != nil {
		t.Fatalf("build: %v\n%s", err, out)
	}
	self, _ := os.Executable()
	testPath, err := exec.LookPath("test")
	if err != nil {
		t.Fatal(err)
	}
	home := filepath.Join(dir, "home")
	unitDir := filepath.Join(home, ".config", "statbus-upgrader")
	if err := os.MkdirAll(filepath.Join(unitDir, "enabled"), 0o755); err != nil {
		t.Fatal(err)
	}
	me := os.Getenv("USER")
	unit := "[Unit]\nDescription=StatBus Upgrader\n[Service]\nType=notify\nWorkingDirectory=%h\n" +
		"ExecStartPre=" + testPath + " \"%i\" = \"%u\"\nExecStart=" + self + "\nRestart=always\nRestartSec=1\n" +
		"Environment=UPGRADER_TEST_UNIT=1\nWatchdogSec=10\nTimeoutStopSec=5\nSyslogIdentifier=statbus-upgrader-%i\n" +
		"[Install]\nWantedBy=default.target\n"
	if err := os.WriteFile(filepath.Join(unitDir, "statbus-upgrader@.service"), []byte(unit), 0o644); err != nil {
		t.Fatal(err)
	}
	inst := "statbus-upgrader@" + me + ".service"
	if err := os.WriteFile(filepath.Join(unitDir, "enabled", inst), nil, 0o644); err != nil {
		t.Fatal(err)
	}
	runDir := filepath.Join(dir, "run")
	sup := exec.Command(prog)
	sup.Env = append(os.Environ(), "HOME="+home, "STATBUS_UPGRADER_RUN_DIR="+runDir)
	if err := sup.Start(); err != nil {
		t.Fatal(err)
	}
	exited := make(chan error, 1)
	go func() { exited <- sup.Wait() }()
	t.Cleanup(func() { _ = sup.Process.Kill() })

	c := supervisor.Client{Path: filepath.Join(runDir, "control")}
	journal := func() string {
		rep, _ := c.Do(supervisor.Request{Op: supervisor.OpJournal, Unit: inst, Lines: 50})
		return strings.Join(rep.Lines, "\n")
	}
	deadline := time.Now().Add(15 * time.Second)
	for {
		rep, err := c.Do(supervisor.Request{Op: supervisor.OpState, Unit: inst})
		if err == nil && rep.State.ActiveState == supervisor.StateActive {
			if rep.State.NRestarts != 0 {
				t.Fatalf("restarts at boot: %+v", rep.State)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("the enabled unit did not come up (%v); journal:\n%s", err, journal())
		}
		time.Sleep(100 * time.Millisecond)
	}
	deadline = time.Now().Add(5 * time.Second)
	for !strings.Contains(journal(), "unit alive") {
		if time.Now().After(deadline) {
			t.Fatalf("journal:\n%s", journal())
		}
		time.Sleep(100 * time.Millisecond)
	}

	if err := sup.Process.Signal(syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-exited:
		if err != nil {
			t.Fatalf("supervisor exit: %v", err)
		}
	case <-time.After(15 * time.Second):
		t.Fatal("supervisor did not exit on SIGTERM")
	}
	recs, err := supervisor.ReadJournal(filepath.Join(home, ".local", "state", "statbus-upgrader", "journal"), nil)
	if err != nil || len(recs) == 0 || !strings.Contains(recs[len(recs)-1].Message, "All units stopped") {
		t.Fatalf("journal after SIGTERM: %v %+v", err, recs)
	}
	if _, err := c.Do(supervisor.Request{Op: supervisor.OpState, Unit: inst}); err == nil {
		t.Fatal("the control socket answered after the supervisor exited")
	}
	if out, err := exec.Command(prog, "is-active").CombinedOutput(); err == nil || !strings.Contains(string(out), "./sb upgrader") {
		t.Fatalf("with arguments: %v %s", err, out)
	}
}
