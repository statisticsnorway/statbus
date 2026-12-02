package k8s

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/testgit"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// The pod host keeps neither configuration nor program and says what does
// instead; each supervisor message is logged once, however often it is sent.
func TestPodHostSaysWhatThePlatformDoesInstead(t *testing.T) {
	var log strings.Builder
	h := &PodHost{Log: &log}
	h.TakeNotify()
	for i := 0; i < 3; i++ {
		h.Notify("WATCHDOG=1")
	}
	h.Notify("READY=1")
	h.AnnounceFloor()
	h.AnnounceFloorIfChanged()
	want := "pod: no systemd notify socket; the kubelet's probes and the pod's restart policy supervise the upgrader\n" +
		"pod: WATCHDOG not sent; the kubelet's probes and the pod's restart policy supervise the upgrader\n" +
		"pod: READY not sent; the kubelet's probes and the pod's restart policy supervise the upgrader\n" +
		"pod: no systemd unit floor; the chart's upgrader Deployment configures the upgrader\n"
	if log.String() != want {
		t.Fatalf("logged:\n%s\nwant:\n%s", log.String(), want)
	}
	for c, instead := range map[upgrade.Concern]string{
		upgrade.ConcernConfig:  "the chart sets the upgrader's environment",
		upgrade.ConcernProgram: "the upgrader image is the program; the handover commit moves it",
	} {
		if h.Manages(c) || h.Instead(c) != instead {
			t.Errorf("concern %d: manages %v, instead %q", c, h.Manages(c), h.Instead(c))
		}
	}
}

// The StatBus clone on the data volume answers git in the project directory
// at the image's commit, fetches tags from origin as discovery does, and
// leaves other repositories' git calls alone (no GIT_DIR in the environment).
func TestPrepareStatBusCloneAnswersGitInTheProjectDirectory(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("GIT_AUTHOR_NAME", "t")
	remote := filepath.Join(dir, "statbus")
	gitIn(t, dir, "init", "-q", "-b", "master", remote)
	gitIn(t, remote, "commit", "-q", "--allow-empty", "-m", "built")
	built := gitIn(t, remote, "rev-parse", "HEAD")
	gitIn(t, remote, "commit", "-q", "--allow-empty", "-m", "release")
	gitIn(t, remote, "tag", "v2026.12.1")

	projDir := filepath.Join(dir, "statbus-image")
	if err := os.MkdirAll(projDir, 0o755); err != nil {
		t.Fatal(err)
	}
	gitDir := filepath.Join(dir, "data", "statbus-git")
	if err := PrepareStatBusClone(gitDir, projDir, remote, built); err != nil {
		t.Fatal(err)
	}
	if head := gitIn(t, projDir, "rev-parse", "HEAD"); head != built {
		t.Fatalf("HEAD in the project directory = %s, want the image's commit %s", head, built)
	}
	gitIn(t, projDir, "fetch", "-q", "--tags", "origin")
	if tags := gitIn(t, projDir, "tag", "--list"); tags != "v2026.12.1" {
		t.Fatalf("tags after discovery fetch = %q", tags)
	}
	if os.Getenv("GIT_DIR") != "" {
		t.Fatal("GIT_DIR set in the process environment")
	}
	// Repeating at the next pod start keeps the clone.
	if err := PrepareStatBusClone(gitDir, projDir, remote, built); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("git", testgit.Args("-C", projDir, "tag", "--list")...)
	cmd.Env = testgit.Env()
	if out, _ := cmd.Output(); strings.TrimSpace(string(out)) != "v2026.12.1" {
		t.Fatalf("tags after a second prepare = %q", out)
	}
}

// ./sb in the project directory is this program, and linking again at the
// next start changes nothing.
func TestLinkProgramMakesDotSbThisProgram(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "sb"), []byte("stale"), 0o755); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		if err := LinkProgram(dir); err != nil {
			t.Fatal(err)
		}
	}
	self, _ := os.Executable()
	if target, err := os.Readlink(filepath.Join(dir, "sb")); err != nil || target != self {
		t.Fatalf("./sb -> %q (%v), want %q", target, err, self)
	}
}
