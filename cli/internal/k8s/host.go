package k8s

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// PodHost is the upgrade.Host of the upgrader pod (ticket c1b7dx step 3,
// S3.4): the pod's restart policy and probes supervise the upgrader, the
// chart sets its environment, and the upgrader image is its program. Each
// step a server's upgrader runs for these logs one line here saying what
// the platform does instead.
type PodHost struct {
	Log io.Writer
	// Runtime returns the site to the source version on a rollback.
	Runtime *GitRuntime

	once sync.Map // one line per message
}

var _ upgrade.Host = (*PodHost)(nil)

func (h *PodHost) logOnce(msg string) {
	if _, seen := h.once.LoadOrStore(msg, true); !seen {
		fmt.Fprintln(h.Log, msg)
	}
}

// TakeNotify: a pod has no systemd notify socket.
func (h *PodHost) TakeNotify() {
	h.logOnce("pod: no systemd notify socket; the kubelet's probes and the pod's restart policy supervise the upgrader")
}

// Notify: readiness and liveness come from the pod's probes.
func (h *PodHost) Notify(state string) {
	h.logOnce(fmt.Sprintf("pod: %s not sent; the kubelet's probes and the pod's restart policy supervise the upgrader", strings.TrimSuffix(state, "=1")))
}

// AnnounceFloor: the chart's Deployment, not a unit file, configures the
// upgrader.
func (h *PodHost) AnnounceFloor() {
	h.logOnce("pod: no systemd unit floor; the chart's upgrader Deployment configures the upgrader")
}

// AnnounceFloorIfChanged: the Deployment changes only by a chart commit.
func (h *PodHost) AnnounceFloorIfChanged() {}

// StampFloor tells the admin page that a systemd unit does not apply.
func (h *PodHost) StampFloor(ctx context.Context, conn *pgx.Conn, interval time.Duration) {
	upgrade.StampFloorState(ctx, conn, "not-applicable", "kubernetes: upgrader Deployment", interval)
}

// Manages: the platform keeps the configuration and the program.
func (h *PodHost) Manages(upgrade.Concern) bool { return false }

// Instead names what keeps each concern in the pod.
func (h *PodHost) Instead(c upgrade.Concern) string {
	switch c {
	case upgrade.ConcernConfig:
		return "the chart sets the upgrader's environment"
	case upgrade.ConcernProgram:
		return "the upgrader image is the program; the handover commit moves it"
	}
	return "the platform keeps it"
}

// ReturnToSource: on a rollback the site goes back to the source version by
// a commit to the site repository (GitRuntime.ReturnToSource).
func (h *PodHost) ReturnToSource(ctx context.Context, sourceSHA string) error {
	if h.Runtime == nil {
		return fmt.Errorf("pod host has no Git runtime to return the site to %s", sourceSHA)
	}
	return h.Runtime.ReturnToSource(ctx, sourceSHA)
}

var _ upgrade.SourceReturner = (*PodHost)(nil)

// PrepareStatBusClone points git in the project directory at a StatBus
// clone on the data volume (a .git file naming gitDir, whose worktree is
// projDir), at the
// commit this image was built from. The upgrader's git calls (discovery of
// releases, commit signature verification, commit metadata) then run as on
// a server. The clone serves discovery and signatures only: migrations come
// from the image's own tree, which is that commit.
func PrepareStatBusClone(gitDir, projDir, remote, commit string) error {
	run := func(args ...string) error {
		cmd := exec.Command("git", append([]string{"--git-dir", gitDir}, args...)...)
		if out, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("git %s: %w: %s", strings.Join(args, " "), err, strings.TrimSpace(string(out)))
		}
		return nil
	}
	if _, err := os.Stat(gitDir); os.IsNotExist(err) {
		if out, err := exec.Command("git", "init", "-q", "--bare", gitDir).CombinedOutput(); err != nil {
			return fmt.Errorf("git init %s: %w: %s", gitDir, err, strings.TrimSpace(string(out)))
		}
	}
	if err := run("config", "core.bare", "false"); err != nil {
		return err
	}
	if err := run("config", "remote.origin.url", remote); err != nil {
		return err
	}
	if err := run("config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"); err != nil {
		return err
	}
	if err := run("cat-file", "-e", commit+"^{commit}"); err != nil {
		if err := run("fetch", "-q", "--tags", "origin", commit); err != nil {
			return err
		}
	}
	if err := run("update-ref", "--no-deref", "HEAD", commit); err != nil {
		return err
	}
	if err := run("config", "core.worktree", projDir); err != nil {
		return err
	}
	// A gitfile, not GIT_DIR in the environment: the site repository's git
	// calls in this process must not see the StatBus clone.
	return os.WriteFile(filepath.Join(projDir, ".git"), []byte("gitdir: "+gitDir+"\n"), 0o644)
}

// LinkProgram makes <projDir>/sb this executable, so the upgrader's ./sb
// calls in the project directory (boot migrate, users) run the image's sb,
// as they run the installed ./sb on a server.
func LinkProgram(projDir string) error {
	self, err := os.Executable()
	if err != nil {
		return fmt.Errorf("find this program: %w", err)
	}
	link := filepath.Join(projDir, "sb")
	if target, err := os.Readlink(link); err == nil && target == self {
		return nil
	}
	_ = os.Remove(link)
	if err := os.Symlink(self, link); err != nil {
		return fmt.Errorf("link %s to %s: %w", link, self, err)
	}
	return nil
}
