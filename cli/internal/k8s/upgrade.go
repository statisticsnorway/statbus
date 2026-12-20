package k8s

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// Upgrade is a Kubernetes site as the upgrader pod reaches it: its site
// repository and GitOps tool, its cluster, its images, the data volume and
// the snapshot volume. GitRuntime embeds it to give sb upgrade service the
// Git implementation of the Runtime (task c1b7dx): the upgrade sequence is
// the server's (cli/internal/upgrade), and every runtime state change it asks
// for is a commit to the site repository, which the GitOps tool applies.
type Upgrade struct {
	Kube      *Kube
	Namespace string
	Repo      string // site repository URL (ssh://...)
	RepoDir   string // working clone
	GitOps    GitOps
	Images    func(version string) []string // every image ref a version runs
	ProjDir   string                        // the checkout ~/statbus: tmp/ (the marker), migrations
	DataDir   string                        // the data volume: pgdata/
	Home      string                        // $HOME: snapshots at upgrade.SnapshotRoot(Home)
	// The site as visitors reach it (https://<SITE_DOMAIN>) and the proxy
	// Service the upgrader asks it through: SetMaintenance waits until the
	// site answers as the marker says.
	SiteURL   string
	ProxyAddr string // proxy:443
	Timeout   time.Duration
	Log       io.Writer
	// Registry is where the site's nodes pull the StatBus images from (the
	// chart's registry value): ghcr.io/statisticsnorway or a mirror.
	Registry string
	// Migrate applies the pending migrations of this image (sb migrate up).
	Migrate func() error
	// DB opens an admin session to the site's database, exempt from the
	// read-only window.
	DB func(ctx context.Context) (*pgx.Conn, error)

	noGrant bool   // the GitOps object answered 403; logged once
	pushed  string // the last revision this upgrader pushed: the desired state
}

// PGDataDir is PostgreSQL's directory on the data volume (PGDATA in db.yaml).
func (u *Upgrade) PGDataDir() string { return filepath.Join(u.DataDir, "pgdata") }

func (u *Upgrade) snapshotRoot() string { return upgrade.SnapshotRoot(u.Home) }

func (u *Upgrade) logf(format string, a ...any) {
	_, _ = fmt.Fprintf(u.Log, time.Now().UTC().Format("15:04:05 ")+format+"\n", a...)
}

// GitOps is the tool that applies the site repository (Argo CD or Flux).
type GitOps interface {
	// Refresh asks the tool to read the repository now instead of at its
	// next poll.
	Refresh() error
	// Applied reports whether revision is applied and healthy, and a
	// one-line state for the log.
	Applied(revision string) (bool, string, error)
	// Unstick ends a sync still running on a revision other than desired
	// (one that waits on resources that will never become healthy), so the
	// desired commit can be applied; it returns the revision it ended.
	Unstick(desired string) (string, error)
}

// setRunning writes running.<svc> in values-site.yaml.
func (u *Upgrade) setRunning(services []string, on bool) error {
	for _, s := range services {
		if err := SetRunning(u.RepoDir, s, on); err != nil {
			return err
		}
	}
	return nil
}

// waitRunning: each service's workload has the wanted replica count and,
// when on, all replicas updated and ready at its version and settings in
// the repository; off means no pod of it is left.
func (u *Upgrade) waitRunning(services []string, on bool) func() (bool, string, error) {
	return func() (bool, string, error) {
		for _, s := range services {
			version, err := ServiceCommitShort(u.RepoDir, s)
			if err != nil {
				return false, "", err
			}
			settings, err := ServiceSettings(u.RepoDir, s)
			if err != nil {
				return false, "", err
			}
			ok, state, err := u.workloadIs(s, on, version, settings)
			if err != nil || !ok {
				return false, state, err
			}
		}
		return true, "", nil
	}
}

func workloadPath(ns, svc string) string {
	if svc == "db" {
		return fmt.Sprintf("/apis/apps/v1/namespaces/%s/statefulsets/db", ns)
	}
	return fmt.Sprintf("/apis/apps/v1/namespaces/%s/deployments/%s", ns, svc)
}

func (u *Upgrade) workloadIs(svc string, on bool, version, settings string) (bool, string, error) {
	var o struct {
		Metadata struct {
			Generation int64 `json:"generation"`
		} `json:"metadata"`
		Spec struct {
			Replicas *int32 `json:"replicas"`
			Template struct {
				Metadata struct {
					Annotations map[string]string `json:"annotations"`
				} `json:"metadata"`
				Spec struct {
					Containers []struct {
						Image string `json:"image"`
					} `json:"containers"`
				} `json:"spec"`
			} `json:"template"`
		} `json:"spec"`
		Status struct {
			ObservedGeneration int64 `json:"observedGeneration"`
			Replicas           int32 `json:"replicas"`
			UpdatedReplicas    int32 `json:"updatedReplicas"`
			ReadyReplicas      int32 `json:"readyReplicas"`
		} `json:"status"`
	}
	if err := u.Kube.Get(workloadPath(u.Namespace, svc), &o); err != nil {
		return false, fmt.Sprintf("%s: %v", svc, err), err
	}
	want := int32(1)
	if !on {
		want = 0
	}
	if o.Spec.Replicas != nil && *o.Spec.Replicas != want {
		return false, fmt.Sprintf("%s: replicas %d, want %d", svc, *o.Spec.Replicas, want), nil
	}
	if o.Status.ObservedGeneration < o.Metadata.Generation {
		return false, svc + ": not yet observed", nil
	}
	if !on {
		if o.Status.Replicas != 0 {
			return false, fmt.Sprintf("%s: %d pod(s) still running", svc, o.Status.Replicas), nil
		}
		if svc == "db" {
			// A StatefulSet reports 0 replicas once its pod is deleted; the
			// pod object may still be terminating.
			var p struct{}
			if err := u.Kube.Get(fmt.Sprintf("/api/v1/namespaces/%s/pods/db-0", u.Namespace), &p); err == nil {
				return false, "db: db-0 still terminating", nil
			}
		}
		return true, "", nil
	}
	c := o.Spec.Template.Spec.Containers
	if svc != "rest" && (len(c) == 0 || !strings.HasSuffix(c[0].Image, ":"+version)) {
		return false, fmt.Sprintf("%s: not yet at %s", svc, version), nil
	}
	// A recreate at the same version changes only the settings: until the
	// workload carries them, its ready pods are the ones about to be
	// replaced (flux box 2026-12-18 01:42: the db restarted under the first
	// start's migrations).
	if settings != "" && o.Spec.Template.Metadata.Annotations["statbus/settings"] != settings {
		return false, fmt.Sprintf("%s: not yet at settings %s", svc, settings), nil
	}
	if o.Status.UpdatedReplicas < want || o.Status.ReadyReplicas < want || o.Status.Replicas != want {
		return false, fmt.Sprintf("%s: %d/%d ready", svc, o.Status.ReadyReplicas, want), nil
	}
	return true, "", nil
}

func (u *Upgrade) git(args ...string) (string, error) {
	cmd := exec.Command("git", args...)
	cmd.Dir = u.RepoDir
	cmd.Env = append(os.Environ(),
		"GIT_AUTHOR_NAME=statbus-upgrader", "GIT_AUTHOR_EMAIL=upgrader@statbus",
		"GIT_COMMITTER_NAME=statbus-upgrader", "GIT_COMMITTER_EMAIL=upgrader@statbus")
	out, err := cmd.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("git %s: %v: %s", strings.Join(args, " "), err, strings.TrimSpace(string(out)))
	}
	return strings.TrimSpace(string(out)), nil
}

func (u *Upgrade) clone() error {
	if err := os.RemoveAll(u.RepoDir); err != nil {
		return err
	}
	out, err := exec.Command("git", "clone", "-q", u.Repo, u.RepoDir).CombinedOutput()
	if err != nil {
		return fmt.Errorf("%v: %s", err, out)
	}
	return nil
}

// commit applies change to the working clone and pushes it, rebasing onto
// a concurrent push (people and the upgrader both write the site
// repository). A change that is already there is no commit (a resumed step
// repeats its commit), and returns "".
func (u *Upgrade) commit(msg string, change func() error) (string, error) {
	for attempt := 1; attempt <= 5; attempt++ {
		if _, err := u.git("fetch", "-q", "origin"); err != nil {
			return "", err
		}
		if _, err := u.git("reset", "-q", "--hard", "@{u}"); err != nil {
			return "", err
		}
		if err := change(); err != nil {
			return "", err
		}
		if _, err := u.git("add", "-A"); err != nil {
			return "", err
		}
		if st, err := u.git("status", "--porcelain"); err != nil {
			return "", err
		} else if st == "" {
			u.refresh()
			return "", nil
		}
		if _, err := u.git("commit", "-q", "-m", msg); err != nil {
			return "", err
		}
		if _, err := u.git("push", "-q", "origin", "HEAD"); err == nil {
			u.refresh()
			rev, err := u.git("rev-parse", "HEAD")
			if err == nil {
				u.pushed = rev
			}
			return rev, err
		} else {
			u.logf("Push attempt %d rejected (%v); fetching again", attempt, err)
		}
	}
	return "", fmt.Errorf("push rejected 5 times")
}

// Without the grant in the GitOps namespace (grant.go) the tool's object
// answers 403. An upgrade still works: the tool takes each push at its own
// poll, and the workloads tell what it applied (waitRunning).
func forbidden(err error) bool {
	var a *APIError
	return errors.As(err, &a) && a.Status == 403
}

func (u *Upgrade) noteNoGrant() {
	if !u.noGrant {
		u.noGrant = true
		u.logf("No grant on the GitOps object: waiting for the tool's own poll, judging from namespace %s", u.Namespace)
	}
}

// unstick ends a sync the GitOps tool still runs on a revision this
// upgrader no longer wants (the docs' "end a stuck sync", the upgrader's
// grant): without it, on a site with no sync timeout, a hook that never ends
// holds every later commit. It reports whether the wait should stop asking:
// a sync was ended, or there is no grant to end one with.
func (u *Upgrade) unstick() bool {
	if u.pushed == "" {
		return false
	}
	ended, err := u.GitOps.Unstick(u.pushed)
	switch {
	case forbidden(err):
		u.noteNoGrant()
		return true
	case err != nil:
		u.logf("Unstick: %v (checking again)", err)
		return false
	case ended != "":
		u.logf("Ended the GitOps tool's sync of %.8s: it was still running while %.8s is the desired state", ended, u.pushed)
		return true
	}
	return false
}

// refresh asks the tool to read the repository now; called after every
// push, and while waiting, so each commit is taken up at once; with the
// grant it also ends a sync stuck on the previous desired state.
func (u *Upgrade) refresh() {
	if err := u.GitOps.Refresh(); forbidden(err) {
		u.noteNoGrant()
	} else if err != nil {
		u.logf("Refresh: %v (continuing; the tool polls)", err)
	}
}
