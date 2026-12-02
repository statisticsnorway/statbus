package upgrade

import (
	"context"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
)

type recordingHost struct {
	calls      []string
	managesAll bool
}

func (h *recordingHost) TakeNotify()             { h.calls = append(h.calls, "take") }
func (h *recordingHost) Notify(state string)     { h.calls = append(h.calls, "notify "+state) }
func (h *recordingHost) AnnounceFloor()          { h.calls = append(h.calls, "announce") }
func (h *recordingHost) AnnounceFloorIfChanged() { h.calls = append(h.calls, "announce-if-changed") }
func (h *recordingHost) StampFloor(context.Context, *pgx.Conn, time.Duration) {
	h.calls = append(h.calls, "stamp")
}

// A Service with no host runs on a server: its supervisor messages reach
// systemd's notify socket as before Host existed; a Service given a host
// sends them there instead.
func TestServiceHostDefaultsToServerAndRoutesNotify(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "host")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = os.RemoveAll(dir) }()
	socketPath := filepath.Join(dir, "n.sock")
	conn, err := net.ListenUnixgram("unixgram", &net.UnixAddr{Name: socketPath, Net: "unixgram"})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = conn.Close() }()
	t.Setenv("NOTIFY_SOCKET", socketPath)
	t.Cleanup(func() { notifySocket = "" })

	d := &Service{projDir: dir}
	if _, ok := d.host().(serverHost); !ok {
		t.Fatalf("default host = %T, want serverHost", d.host())
	}
	d.host().TakeNotify()
	d.host().Notify("READY=1")
	_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	buf := make([]byte, 64)
	n, _, err := conn.ReadFromUnix(buf)
	if err != nil || string(buf[:n]) != "READY=1" {
		t.Fatalf("socket got %q (%v), want READY=1", buf[:n], err)
	}

	h := &recordingHost{}
	d.UseHost(h)
	d.host().Notify("WATCHDOG=1")
	d.host().AnnounceFloorIfChanged()
	if len(h.calls) != 2 || h.calls[0] != "notify WATCHDOG=1" || h.calls[1] != "announce-if-changed" {
		t.Fatalf("host calls = %v", h.calls)
	}
}

func (h *recordingHost) Manages(Concern) bool {
	h.calls = append(h.calls, "manages")
	return h.managesAll
}

// On a server the configuration steps run ./sb config generate in the
// project directory with the progress-log source each site names; on a host
// that leaves the configuration to the platform they run nothing.
func TestConfigStepsRunOnlyWhereTheHostKeepsConfig(t *testing.T) {
	dir := t.TempDir()
	sb := "#!/bin/sh\necho \"$0 $*\" >> calls\necho generated\n"
	for _, name := range []string{"sb", "sb.old"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(sb), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	d := &Service{projDir: dir}
	if out, err := d.configGenerateOutput(); err != nil {
		t.Fatalf("server generate: %v %s", err, out)
	}
	var log strings.Builder
	if err := d.configGenerateToLog(dir, &log, "rollback-config-generate", nil, "./sb.old"); err != nil {
		t.Fatal(err)
	}
	calls, _ := os.ReadFile(filepath.Join(dir, "calls"))
	if string(calls) != "./sb config generate\n./sb.old config generate\n" {
		t.Fatalf("server ran %q", calls)
	}
	if !strings.Contains(log.String(), "rollback-config-generate") {
		t.Fatalf("progress log lacks the source label: %q", log.String())
	}

	_ = os.Remove(filepath.Join(dir, "calls"))
	h := &recordingHost{}
	d.UseHost(h)
	if out, err := d.configGenerateOutput(); err != nil || out != "" {
		t.Fatalf("platform generate: %q %v", out, err)
	}
	if err := d.configGenerateToLog(dir, &log, "config-generate", nil, "./sb"); err != nil {
		t.Fatal(err)
	}
	if moved, err := d.migrateSecrets(dir); err != nil || moved != nil {
		t.Fatalf("platform migrateSecrets: %v %v", moved, err)
	}
	if err := d.loadOperatorCredentials(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(dir, "calls")); !os.IsNotExist(err) {
		t.Fatal("a platform-kept configuration still ran config generate")
	}
}

func (h *recordingHost) Instead(c Concern) string {
	if c == ConcernConfig {
		return "the chart sets the environment"
	}
	return "the upgrader image is the program"
}

// Where the platform keeps a concern, each step for it logs one line naming
// the step and what keeps it instead, and runs nothing.
func TestPlatformKeptStepsLogWhatKeepsThemInstead(t *testing.T) {
	dir := t.TempDir()
	d := &Service{projDir: dir}
	d.UseHost(&recordingHost{})
	out := captureStdout(t, func() {
		_ = d.loadOperatorCredentials()
		_, _ = d.migrateSecrets(dir)
		_, _ = d.configGenerateOutput()
		_ = d.configGenerateToLog(dir, io.Discard, "rollback-config-generate", nil, "./sb.old")
		_, _ = d.checkoutTarget("abc")
		_ = d.restoreGitState("v1", nil)
		d.restoreBinary(nil)
		d.syncRolePasswordsBeforeConnect(context.Background())
	})
	want := []string{
		"Load .env.credentials: not run here, the chart sets the environment",
		"Move secrets to .env.credentials: not run here, the chart sets the environment",
		"./sb config generate: not run here, the chart sets the environment",
		"./sb.old config generate (rollback-config-generate): not run here, the chart sets the environment",
		"git checkout of the target: not run here, the upgrader image is the program",
		"Restore the git checkout: not run here, the upgrader image is the program",
		"Restore ./sb from ./sb.old: not run here, the upgrader image is the program",
		"Compare the database role passwords with .env: not run here, the chart sets the environment",
	}
	if got := strings.Split(strings.TrimSpace(out), "\n"); strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Fatalf("logged:\n%s\nwant:\n%s", out, strings.Join(want, "\n"))
	}
}

// On a server the program steps run git in the project directory as before:
// pin pre-upgrade, check out the target, delete the branch.
func TestProgramStepsRunGitOnServer(t *testing.T) {
	dir := t.TempDir()
	git := func(args ...string) string {
		out, err := runCommandOutput(dir, "git", args...)
		if err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
		return strings.TrimSpace(out)
	}
	git("init", "-q", "-b", "master")
	git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "one")
	first := git("rev-parse", "HEAD")
	git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "two")
	d := &Service{projDir: dir}
	if out, err := d.pinPreUpgrade(dir); err != nil {
		t.Fatalf("pin: %v %s", err, out)
	}
	if out, err := d.checkoutTarget(first); err != nil {
		t.Fatalf("checkout: %v %s", err, out)
	}
	if git("rev-parse", "HEAD") != first || git("rev-parse", "pre-upgrade") == first {
		t.Fatal("checkout or pin did not happen")
	}
	d.dropPreUpgrade()
	if _, err := runCommandOutput(dir, "git", "rev-parse", "--verify", "pre-upgrade"); err == nil {
		t.Fatal("pre-upgrade branch still exists")
	}
}

type returningHost struct {
	recordingHost
	returnedTo string
}

func (h *returningHost) ReturnToSource(_ context.Context, sha string) error {
	h.returnedTo = sha
	return nil
}

// Where the host keeps the program, a rollback's restore of the source tree
// returns the site to the commit pinned as pre-upgrade, which the host does
// (the pod commits the source version); the git checkout is not touched.
func TestRollbackReturnsAProgramKeepingHostToThePinnedSource(t *testing.T) {
	dir := t.TempDir()
	git := func(args ...string) string {
		out, err := runCommandOutput(dir, "git", args...)
		if err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
		return strings.TrimSpace(out)
	}
	git("init", "-q", "-b", "master")
	git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "source")
	source := git("rev-parse", "HEAD")
	d := &Service{projDir: dir}
	h := &returningHost{}
	d.UseHost(h)
	if out, err := d.pinPreUpgrade(dir); err != nil {
		t.Fatalf("pin in the clone: %v %s", err, out)
	}
	git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "target")
	if err := d.restoreGitState("", nil); err != nil {
		t.Fatal(err)
	}
	if h.returnedTo != source {
		t.Fatalf("returned to %q, want the pinned source %s", h.returnedTo, source)
	}
	if git("rev-parse", "HEAD") == source {
		t.Fatal("the git checkout was moved; the host returns the program")
	}
}
