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
			os.Stdout.WriteString("unit alive\n")
			time.Sleep(200 * time.Millisecond)
		}
	}
	os.Exit(m.Run())
}

// The image's wiring end to end: the supervisor starts the enabled unit at
// boot, systemctl and journalctl (links to the same program) reach it, and
// SIGTERM stops the unit and ends the supervisor.
func TestSupervisorProcess(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "su")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	bin := filepath.Join(dir, "bin")
	if err := os.MkdirAll(bin, 0o755); err != nil {
		t.Fatal(err)
	}
	prog := filepath.Join(bin, "statbus-upgrader")
	if out, err := exec.Command("go", "build", "-o", prog, ".").CombinedOutput(); err != nil {
		t.Fatalf("build: %v\n%s", err, out)
	}
	for _, name := range []string{"systemctl", "journalctl"} {
		if err := os.Symlink("statbus-upgrader", filepath.Join(bin, name)); err != nil {
			t.Fatal(err)
		}
	}
	self, _ := os.Executable()
	testPath, err := exec.LookPath("test")
	if err != nil {
		t.Fatal(err)
	}
	home := filepath.Join(dir, "home")
	unitDir := filepath.Join(home, ".config", "systemd", "user")
	wants := filepath.Join(unitDir, "default.target.wants")
	if err := os.MkdirAll(wants, 0o755); err != nil {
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
	if err := os.Symlink("../statbus-upgrader@.service", filepath.Join(wants, inst)); err != nil {
		t.Fatal(err)
	}
	env := append(os.Environ(), "HOME="+home, "STATBUS_UPGRADER_RUN_DIR="+filepath.Join(dir, "run"), "PATH="+bin+":"+os.Getenv("PATH"))

	sup := exec.Command(prog)
	sup.Env = env
	if err := sup.Start(); err != nil {
		t.Fatal(err)
	}
	exited := make(chan error, 1)
	go func() { exited <- sup.Wait() }()
	t.Cleanup(func() { _ = sup.Process.Kill() })

	ctl := func(name string, args ...string) (string, int) {
		c := exec.Command(filepath.Join(bin, name), args...)
		c.Env = env
		out, err := c.CombinedOutput()
		code := 0
		if ee, ok := err.(*exec.ExitError); ok {
			code = ee.ExitCode()
		}
		return string(out), code
	}
	deadline := time.Now().Add(15 * time.Second)
	for {
		if out, _ := ctl("systemctl", "--user", "is-active", inst); out == "active\n" {
			break
		}
		if time.Now().After(deadline) {
			out, _ := ctl("journalctl", "--user", "-n", "50")
			t.Fatalf("the enabled unit did not come up at boot; journal:\n%s", out)
		}
		time.Sleep(100 * time.Millisecond)
	}
	if out, code := ctl("journalctl", "--user", "-u", "statbus-upgrader@*", "-n", "40", "--no-pager"); code != 0 || !strings.Contains(out, "unit alive") {
		t.Fatalf("journalctl: %d\n%s", code, out)
	}
	if out, code := ctl("systemctl", "--user", "show", inst, "-p", "NRestarts", "--value"); code != 0 || out != "0\n" {
		t.Fatalf("show NRestarts: %q %d", out, code)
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
	if out, _ := ctl("journalctl", "--user", "-n", "3"); !strings.Contains(out, "All units stopped") {
		t.Fatalf("journal after SIGTERM:\n%s", out)
	}
	if out, code := ctl("systemctl", "--user", "is-active", inst); code != 1 || !strings.Contains(out, "Failed to connect to bus") {
		t.Fatalf("systemctl without a supervisor: %q %d", out, code)
	}
}
