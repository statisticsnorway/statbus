package k8s

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/dbsupervise"
)

// Upgrade moves a Kubernetes site to a new StatBus version through its site
// repository (design sheet 9c, D6). It runs in the upgrader pod: a
// long-running pod of the site's db image, placed on the db's node with the
// db's data and backup volumes mounted. That pod is the Kubernetes
// counterpart of the server host where sb runs: snapshot and restore are
// the server upgrader's file copy, with PostgreSQL held stopped by sb db
// supervise (dbsupervise.Volumes).
//
// Order, and why:
//  1. Preflight: every image of the target exists and its chart can be
//     fetched. A missing image would replace pods that never start (failure
//     test F-i); nothing has changed yet, so a refusal leaves the site as
//     it was.
//  2. Maintenance: Caddy serves the maintenance page (marker, see
//     Maintenance), so users see why the site pauses instead of errors.
//  3. Snapshot: hold PostgreSQL stopped, copy the data directory, release.
//     The snapshot is the way back if the target's migrations fail.
//  4. Commit: values-site.yaml gets the target version and the chart of
//     the target, pushed to the site repository (rebase and retry on a
//     concurrent human push). This is the one change; the GitOps tool rolls
//     it out, the upgrader pod included.
//  5. Converge: the GitOps tool reports the commit applied and healthy, and
//     the migrate Job of the target has succeeded.
//  6. Normal: the marker is cleared and the site answers normally.
//
// The commit replaces the upgrader pod too (its image follows commitShort),
// so the run that made the commit usually ends there. Progress is recorded
// in StateFile on the backup volume before each step that cannot be
// repeated blindly, and every upgrader pod calls Resume when it starts: it
// finishes the upgrade, or the rollback, from that record. A failed
// convergence rolls back: revert the commit, end a stuck sync, replace a db
// pod stuck on the failed version, restore the snapshot, maintenance off.
type Upgrade struct {
	Kube      *Kube
	Namespace string
	Target    string // commitShort to run (Run only)
	Repo      string // site repository URL (ssh://...)
	RepoDir   string // working clone
	GitOps    GitOps
	Images    func(version string) []string // every image ref a version runs
	Vol       dbsupervise.Volumes
	Maint     Maintenance
	Timeout   time.Duration
	Log       io.Writer
	// ChartFrom writes the chart of version into dir/chart, so the version
	// and the chart change in one commit. A rollback takes the chart back
	// from Git history instead (the revert).
	ChartFrom func(version, dir string) error

	upgradeRev string
	noGrant    bool // the GitOps object answered 403; logged once
}

// StateFile, on the backup volume next to the snapshot it refers to,
// records an upgrade in progress, so an upgrader pod started after the
// commit (the commit replaces it) knows what to finish.
const StateFile = "k8s-upgrade.json"

// State is the content of StateFile.
type State struct {
	From       string `json:"from"`
	To         string `json:"to"`
	Phase      string `json:"phase"`                 // snapshotted, committed, rolling-back, restored
	UpgradeRev string `json:"upgrade_rev,omitempty"` // the commit that set To
}

func (u *Upgrade) statePath() string { return filepath.Join(u.Vol.BackupDir, StateFile) }

func (u *Upgrade) readState() (*State, error) {
	b, err := os.ReadFile(u.statePath())
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var s State
	if err := json.Unmarshal(b, &s); err != nil {
		return nil, fmt.Errorf("%s: %w", u.statePath(), err)
	}
	return &s, nil
}

func (u *Upgrade) writeState(s State) error {
	b, _ := json.Marshal(s)
	tmp := u.statePath() + ".tmp"
	if err := os.WriteFile(tmp, append(b, '\n'), 0600); err != nil {
		return err
	}
	return os.Rename(tmp, u.statePath())
}

func (u *Upgrade) clearState() error {
	if err := os.Remove(u.statePath()); err != nil && !os.IsNotExist(err) {
		return err
	}
	return nil
}

// GitOps is the tool that applies the site repository (Argo CD or Flux).
type GitOps interface {
	// Refresh asks the tool to read the repository now instead of at its
	// next poll.
	Refresh() error
	// Applied reports whether revision is applied and healthy, and a
	// one-line state for the log.
	Applied(revision string) (bool, string, error)
	// Unstick ends a sync that waits on resources that will never become
	// healthy, so a reverting commit can be applied.
	Unstick() error
	// Targets reports whether the tool's current or last operation is for
	// revision, so nothing of an older revision (such as a retried sync of
	// a failed upgrade and its migrate hook) can still run.
	Targets(revision string) (bool, error)
}

func (u *Upgrade) logf(format string, a ...any) {
	fmt.Fprintf(u.Log, time.Now().UTC().Format("15:04:05 ")+format+"\n", a...)
}

// ErrInProgress means an earlier upgrade is not finished; Resume finishes it.
var ErrInProgress = errors.New("an upgrade is in progress")

// Run starts the upgrade to u.Target. The commit replaces this pod (its
// image follows commitShort), so Run normally ends with the pod; the next
// upgrader pod's Resume carries the upgrade on. Run itself also carries on
// while it lives, so the outcome is the same whichever pod gets there.
func (u *Upgrade) Run() error {
	u.logf("Upgrade of namespace %s to %s", u.Namespace, u.Target)
	if st, err := u.readState(); err != nil {
		return err
	} else if st != nil {
		return fmt.Errorf("%w (%s -> %s, %s); the upgrader pod finishes it when it starts", ErrInProgress, st.From, st.To, st.Phase)
	}
	for _, ref := range u.Images(u.Target) {
		ok, err := ImageExists(ref)
		if err != nil {
			return fmt.Errorf("preflight: %w (nothing changed)", err)
		}
		if !ok {
			return fmt.Errorf("preflight: image %s does not exist; nothing changed", ref)
		}
		u.logf("Preflight: %s exists", ref)
	}
	if err := u.clone(); err != nil {
		return fmt.Errorf("clone site repository: %w (nothing changed)", err)
	}
	// Everything the commit needs is checked before the site pauses: a
	// chart that cannot be fetched is found here, not after the
	// maintenance page is on.
	check := filepath.Join(os.TempDir(), "chart-check")
	_ = os.RemoveAll(check)
	if err := u.ChartFrom(u.Target, check); err != nil {
		return fmt.Errorf("chart of %s: %w (nothing changed)", u.Target, err)
	}
	from, err := CommitShort(u.RepoDir)
	if err != nil {
		return err
	}
	if from == u.Target {
		return fmt.Errorf("site already runs %s; nothing to do", u.Target)
	}
	if err := u.Maint.On(); err != nil {
		return fmt.Errorf("maintenance page: %w (nothing changed)", err)
	}
	u.logf("Maintenance page on")
	began := time.Now()
	if err := u.Vol.Hold("snapshot before upgrade to "+u.Target, 5*time.Minute); err != nil {
		_ = u.Vol.Release()
		_ = u.Maint.Off()
		return fmt.Errorf("stop the database for the snapshot: %w (nothing changed)", err)
	}
	snap, err := u.Vol.Snapshot()
	if rerr := u.Vol.Release(); rerr != nil && err == nil {
		err = rerr
	}
	if err != nil {
		_ = u.Maint.Off()
		return fmt.Errorf("snapshot: %w (nothing changed)", err)
	}
	u.logf("Snapshot of %s taken in %s at %s", from, time.Since(began).Truncate(time.Second), snap)
	st := State{From: from, To: u.Target, Phase: "snapshotted"}
	if err := u.writeState(st); err != nil {
		_ = u.Maint.Off()
		return err
	}
	rev, err := u.commitVersion(u.Target, fmt.Sprintf("upgrade %s -> %s", from, u.Target))
	if err != nil {
		_ = u.clearState()
		_ = u.Maint.Off()
		return fmt.Errorf("commit: %w (nothing changed)", err)
	}
	st.Phase, st.UpgradeRev = "committed", rev
	if err := u.writeState(st); err != nil {
		return err
	}
	u.logf("Committed %s as %s", u.Target, rev)
	return u.finishUpgrade(st)
}

// Resume finishes what StateFile records, if anything. Every upgrader pod
// calls it when it starts, as ./sb install finishes an interrupted upgrade
// on a server.
func (u *Upgrade) Resume() error {
	st, err := u.readState()
	if err != nil || st == nil {
		return err
	}
	u.logf("Resuming the upgrade %s -> %s (%s)", st.From, st.To, st.Phase)
	if err := u.clone(); err != nil {
		return fmt.Errorf("clone site repository: %w", err)
	}
	u.Target = st.To
	switch st.Phase {
	case "snapshotted":
		// Died between snapshot and push. If the push happened, the
		// repository names the target: carry on. If not, nothing changed.
		v, err := CommitShort(u.RepoDir)
		if err != nil {
			return err
		}
		if v != st.To {
			u.logf("The upgrade commit was never pushed; nothing changed")
			if err := u.Maint.Off(); err != nil {
				return err
			}
			return u.clearState()
		}
		rev, _, err := u.lastVersionChange()
		if err != nil {
			return err
		}
		st.Phase, st.UpgradeRev = "committed", rev
		if err := u.writeState(*st); err != nil {
			return err
		}
		return u.finishUpgrade(*st)
	case "committed":
		return u.finishUpgrade(*st)
	case "rolling-back":
		u.upgradeRev = st.UpgradeRev
		return u.finishRollback(*st)
	case "restored":
		head, err := u.git("rev-parse", "HEAD")
		if err != nil {
			return err
		}
		return u.finishRestored(*st, head)
	default:
		return fmt.Errorf("%s: unknown phase %q", StateFile, st.Phase)
	}
}

func (u *Upgrade) finishUpgrade(st State) error {
	u.upgradeRev = st.UpgradeRev
	if err := u.converge(st.UpgradeRev); err != nil {
		u.logf("Upgrade failed: %v", err)
		if rbErr := u.Rollback(st); rbErr != nil {
			return fmt.Errorf("upgrade failed (%v) and rollback failed: %w", err, rbErr)
		}
		return fmt.Errorf("upgrade to %s failed and was rolled back to %s: %w", st.To, st.From, err)
	}
	if err := u.Maint.Off(); err != nil {
		return fmt.Errorf("normal page after upgrade: %w", err)
	}
	if err := u.clearState(); err != nil {
		return err
	}
	u.logf("Upgraded to %s", st.To)
	return nil
}

// Rollback returns the site to st.From with the data of the snapshot. The
// hold is set before the revert is pushed: the revert replaces the db pod
// and this pod, and the new db pod must start held, never on the data the
// failed migration left.
func (u *Upgrade) Rollback(st State) error {
	u.logf("Rolling back to %s", st.From)
	u.unstick()
	if err := u.Vol.SetHold("rollback to " + st.From); err != nil {
		return err
	}
	st.Phase = "rolling-back"
	if err := u.writeState(st); err != nil {
		return err
	}
	return u.finishRollback(st)
}

// finishRollback brings the site back to st.From: the upgrade commit
// reverted (once), the snapshot restored while PostgreSQL is held, the
// revert applied, the maintenance page off. Each step is safe to repeat,
// so the next upgrader pod (the revert replaces this one) calls it again.
func (u *Upgrade) finishRollback(st State) error {
	if err := u.Vol.SetHold("rollback to " + st.From); err != nil {
		return err
	}
	v, err := CommitShort(u.RepoDir)
	if err != nil {
		return err
	}
	if v == st.To {
		rev, err := u.revert(fmt.Sprintf("rollback %s -> %s", st.To, st.From))
		if err != nil {
			return fmt.Errorf("revert commit: %w", err)
		}
		u.logf("Committed %s as %s", st.From, rev)
	}
	revertRev, err := u.git("rev-parse", "HEAD")
	if err != nil {
		return err
	}
	u.refresh()
	// A StatefulSet with OrderedReady replaces a pod only once it was Ready,
	// so a db pod stuck on a broken image stays broken (F-i), and one that
	// is held is not Ready either. Delete it; the StatefulSet recreates it
	// from the reverted template, held.
	if err := u.replaceUnready("db-0"); err != nil {
		u.logf("Replacing db-0: %v (continuing)", err)
	}
	if err := u.Vol.WaitHeld(10 * time.Minute); err != nil {
		return fmt.Errorf("db of %s did not come up held: %w", st.From, err)
	}
	began := time.Now()
	if err := u.Vol.Restore(); err != nil {
		return fmt.Errorf("restore snapshot: %w", err)
	}
	u.logf("Snapshot restored in %s", time.Since(began).Truncate(time.Second))
	// Recorded before the release: a later upgrader pod must not restore
	// again over a database that has run since.
	st.Phase = "restored"
	if err := u.writeState(st); err != nil {
		return err
	}
	return u.finishRestored(st, revertRev)
}

// finishRestored ends a rollback whose snapshot is back: PostgreSQL
// released, the revert applied, the maintenance page off.
func (u *Upgrade) finishRestored(st State, revertRev string) error {
	if err := u.waitTargets(revertRev, st.From); err != nil {
		return err
	}
	if err := u.Vol.Release(); err != nil {
		return err
	}
	if err := u.waitApplied(revertRev, st.From); err != nil {
		return err
	}
	if err := u.Maint.Off(); err != nil {
		return fmt.Errorf("normal page after rollback: %w", err)
	}
	if err := u.clearState(); err != nil {
		return err
	}
	u.logf("Rolled back to %s", st.From)
	return nil
}

// waitTargets keeps PostgreSQL held until the GitOps tool works on the
// revert. Argo CD retries a failed sync (syncPolicy retry), and each retry
// recreates the failed version's migrate hook; released too early, that
// hook runs the failing migration again over the restored data.
func (u *Upgrade) waitTargets(rev, from string) error {
	deadline := time.Now().Add(u.Timeout)
	for {
		ok, err := u.targets(rev, from)
		if err == nil && ok {
			return nil
		}
		u.unstick()
		u.refresh()
		if time.Now().After(deadline) {
			return fmt.Errorf("the GitOps tool did not take up %.8s within %s (err=%v)", rev, u.Timeout, err)
		}
		time.Sleep(5 * time.Second)
	}
}

// converge waits until the GitOps tool has applied rev and the target's
// migrate Job has succeeded. The Job is watched from the start: on Argo CD
// it is a Sync hook, so a failing migration keeps the sync from ever being
// reported applied, and only the Job tells.
func (u *Upgrade) converge(rev string) error {
	u.refresh()
	job := "migrate-" + u.Target
	deadline := time.Now().Add(u.Timeout)
	applied, migrated := false, false
	last := ""
	for {
		if !applied {
			ok, state, err := u.applied(rev, u.Target)
			if err == nil && ok {
				applied = true
				u.logf("Applied: %s", state)
			} else if state != last {
				u.logf("Waiting: %s", state)
				last = state
			}
		}
		if !migrated {
			var j struct {
				Status struct {
					Succeeded int `json:"succeeded"`
					Failed    int `json:"failed"`
				} `json:"status"`
			}
			if err := u.Kube.Get(fmt.Sprintf("/apis/batch/v1/namespaces/%s/jobs/%s", u.Namespace, job), &j); err == nil {
				if j.Status.Succeeded > 0 {
					migrated = true
					u.logf("Migrations of %s applied (job %s)", u.Target, job)
				} else if j.Status.Failed > 0 {
					return fmt.Errorf("migrations of %s failed (job %s; its log says why)", u.Target, job)
				}
			}
		}
		if applied && migrated {
			return nil
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("not converged within %s (applied=%v migrated=%v, last: %s)", u.Timeout, applied, migrated, last)
		}
		time.Sleep(5 * time.Second)
	}
}

func (u *Upgrade) waitApplied(rev, version string) error {
	u.refresh()
	deadline := time.Now().Add(u.Timeout)
	last := ""
	for {
		ok, state, err := u.applied(rev, version)
		if err == nil && ok {
			u.logf("Applied: %s", state)
			return nil
		}
		if state != last {
			u.logf("Waiting: %s", state)
			last = state
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("revision %s not applied and healthy within %s (last: %s)", rev, u.Timeout, state)
		}
		time.Sleep(5 * time.Second)
	}
}

func (u *Upgrade) replaceUnready(pod string) error {
	var p struct {
		Status struct {
			Conditions []struct{ Type, Status string } `json:"conditions"`
		} `json:"status"`
	}
	path := fmt.Sprintf("/api/v1/namespaces/%s/pods/%s", u.Namespace, pod)
	if err := u.Kube.Get(path, &p); err != nil {
		return err
	}
	for _, c := range p.Status.Conditions {
		if c.Type == "Ready" && c.Status == "True" {
			return nil
		}
	}
	u.logf("Deleting unready pod %s so its controller recreates it from the reverted version", pod)
	return u.Kube.Delete(path)
}

// git runs git in the working clone as the upgrader: every commit it makes
// (version, revert, amend) carries this identity, whatever the container's
// git configuration (a Job has none).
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

// commitVersion sets commitShort and pushes, rebasing onto a concurrent
// push (people and the upgrader both write the site repository).
func (u *Upgrade) commitVersion(version, msg string) (string, error) {
	for attempt := 1; attempt <= 5; attempt++ {
		if _, err := u.git("pull", "-q", "--rebase"); err != nil {
			return "", err
		}
		if err := SetCommitShort(u.RepoDir, version); err != nil {
			return "", err
		}
		paths := []string{ValuesFile}
		if u.ChartFrom != nil {
			if err := u.ChartFrom(version, u.RepoDir); err != nil {
				return "", fmt.Errorf("chart of %s: %w", version, err)
			}
			paths = append(paths, "chart")
		}
		if _, err := u.git(append([]string{"add", "-A", "--"}, paths...)...); err != nil {
			return "", err
		}
		if _, err := u.git("commit", "-q", "-m", msg); err != nil {
			return "", err
		}
		if _, err := u.git("push", "-q", "origin", "HEAD"); err == nil {
			u.refresh()
			return u.git("rev-parse", "HEAD")
		} else {
			u.logf("Push attempt %d rejected (%v); rebasing", attempt, err)
			if _, rerr := u.git("reset", "-q", "--hard", "HEAD~1"); rerr != nil {
				return "", rerr
			}
		}
	}
	return "", fmt.Errorf("push rejected 5 times")
}

// lastVersionChange returns the commit that last changed commitShort in
// values-site.yaml (the upgrade commit, even if people pushed after it) and
// the commitShort before it.
func (u *Upgrade) lastVersionChange() (rev, prev string, err error) {
	out, err := u.git("log", "--format=%H", "-G^commitShort:", "--", ValuesFile)
	if err != nil {
		return "", "", err
	}
	revs := strings.Fields(out)
	if len(revs) < 2 {
		return "", "", fmt.Errorf("no earlier version in the site repository's history")
	}
	before, err := u.git("show", revs[0]+"~1:"+ValuesFile)
	if err != nil {
		return "", "", err
	}
	for _, l := range strings.Split(before, "\n") {
		if v, ok := strings.CutPrefix(l, "commitShort:"); ok {
			return revs[0], strings.Trim(strings.TrimSpace(v), `"'`), nil
		}
	}
	return "", "", fmt.Errorf("commitShort missing in %s before %.8s", ValuesFile, revs[0])
}

// revert undoes the upgrade commit (version and chart together) with a new
// commit, rebasing onto a concurrent push.
func (u *Upgrade) revert(msg string) (string, error) {
	if u.upgradeRev == "" {
		return "", fmt.Errorf("no upgrade commit to revert")
	}
	for attempt := 1; attempt <= 5; attempt++ {
		if _, err := u.git("pull", "-q", "--rebase"); err != nil {
			return "", err
		}
		if _, err := u.git("revert", "--no-edit", u.upgradeRev); err != nil {
			return "", err
		}
		if _, err := u.git("commit", "--amend", "-q", "-m", msg); err != nil {
			return "", err
		}
		if _, err := u.git("push", "-q", "origin", "HEAD"); err == nil {
			u.refresh()
			return u.git("rev-parse", "HEAD")
		} else {
			u.logf("Push attempt %d rejected (%v); rebasing", attempt, err)
			if _, rerr := u.git("reset", "-q", "--hard", "HEAD~1"); rerr != nil {
				return "", rerr
			}
		}
	}
	return "", fmt.Errorf("push rejected 5 times")
}

// Maintenance turns the maintenance page on and off through the marker
// file Caddy already watches on every deployment (/statbus-maintenance/active,
// caddy/templates). On Kubernetes that directory is ConfigMap
// statbus-maintenance; the upgrader sets or clears its key "active". The
// state survives a Caddy restart, and Caddy runs the same Caddyfile as under
// Compose (no admin API opened on the pod network). The kubelet updates a
// mounted ConfigMap within about a minute, so On and Off wait until the site
// answers accordingly.
type Maintenance struct {
	Kube      *Kube
	Namespace string
	SiteURL   string // https://<SITE_DOMAIN>, reached through the proxy Service
	ProxyAddr string // proxy:443
}

func (m Maintenance) set(on bool) error {
	data := map[string]any{"active": nil}
	if on {
		data["active"] = "upgrade in progress\n"
	}
	return m.Kube.MergePatch(fmt.Sprintf("/api/v1/namespaces/%s/configmaps/statbus-maintenance", m.Namespace), map[string]any{"data": data})
}

func (m Maintenance) wait(want503 bool) error {
	host := strings.TrimPrefix(strings.TrimPrefix(m.SiteURL, "https://"), "http://")
	client := &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
		TLSClientConfig: &tls.Config{ServerName: host, InsecureSkipVerify: true},
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, m.ProxyAddr)
		},
	}}
	deadline := time.Now().Add(3 * time.Minute)
	for {
		resp, err := client.Get("https://" + host + "/")
		if err == nil {
			resp.Body.Close()
			if (resp.StatusCode == http.StatusServiceUnavailable) == want503 {
				return nil
			}
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("site did not switch maintenance=%v within 3m (last: %v %v)", want503, resp, err)
		}
		time.Sleep(3 * time.Second)
	}
}

// IsOn reports whether the maintenance marker is set.
func (m Maintenance) IsOn() bool {
	var cm struct {
		Data map[string]string `json:"data"`
	}
	if err := m.Kube.Get(fmt.Sprintf("/api/v1/namespaces/%s/configmaps/statbus-maintenance", m.Namespace), &cm); err != nil {
		return false
	}
	_, on := cm.Data["active"]
	return on
}

func (m Maintenance) On() error {
	if err := m.set(true); err != nil {
		return err
	}
	return m.wait(true)
}

func (m Maintenance) Off() error {
	if err := m.set(false); err != nil {
		return err
	}
	return m.wait(false)
}

// ReadFileOr returns the file's content or nil when path is empty.
func ReadFileOr(path string) ([]byte, error) {
	if path == "" {
		return nil, nil
	}
	return os.ReadFile(filepath.Clean(path))
}

// Without the grant in the GitOps namespace (cli/internal/k8s/grant.go) the
// tool's object answers 403. An upgrade still works: the tool finds each
// push at its own poll, and the site namespace tells what it applied.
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

// refresh asks the tool to read the repository now; called after every
// push, so each commit of an upgrade is taken up at once.
func (u *Upgrade) refresh() {
	if err := u.GitOps.Refresh(); forbidden(err) {
		u.noteNoGrant()
	} else if err != nil {
		u.logf("Refresh: %v (continuing; the tool polls)", err)
	}
}

func (u *Upgrade) unstick() {
	if err := u.GitOps.Unstick(); forbidden(err) {
		u.noteNoGrant()
	} else if err != nil {
		u.logf("Ending the stuck sync: %v (continuing)", err)
	}
}

// applied: the tool reports rev applied and healthy, or, without the
// grant, every workload of the site runs version and is rolled out.
func (u *Upgrade) applied(rev, version string) (bool, string, error) {
	ok, state, err := u.GitOps.Applied(rev)
	if !forbidden(err) {
		return ok, state, err
	}
	u.noteNoGrant()
	return u.siteRuns(version, true)
}

// targets: the tool works on rev, or, without the grant, the workloads'
// templates name version again (the revert is applied; a retry of the
// failed sync would put the failed version back).
func (u *Upgrade) targets(rev, version string) (bool, error) {
	ok, err := u.GitOps.Targets(rev)
	if !forbidden(err) {
		return ok, err
	}
	u.noteNoGrant()
	ok, _, err = u.siteRuns(version, false)
	return ok, err
}

// siteWorkloads are the chart's workloads that run a StatBus image.
var siteWorkloads = []struct{ kind, name string }{
	{"statefulsets", "db"}, {"deployments", "app"}, {"deployments", "worker"}, {"deployments", "proxy"},
}

// siteRuns reports whether every site workload's template runs version
// and, with rolledOut, whether each has all replicas updated and ready.
func (u *Upgrade) siteRuns(version string, rolledOut bool) (bool, string, error) {
	for _, w := range siteWorkloads {
		var o struct {
			Metadata struct {
				Generation int64 `json:"generation"`
			} `json:"metadata"`
			Spec struct {
				Replicas *int32 `json:"replicas"`
				Template struct {
					Spec struct {
						Containers []struct {
							Image string `json:"image"`
						} `json:"containers"`
					} `json:"spec"`
				} `json:"template"`
			} `json:"spec"`
			Status struct {
				ObservedGeneration int64 `json:"observedGeneration"`
				UpdatedReplicas    int32 `json:"updatedReplicas"`
				ReadyReplicas      int32 `json:"readyReplicas"`
			} `json:"status"`
		}
		if err := u.Kube.Get(fmt.Sprintf("/apis/apps/v1/namespaces/%s/%s/%s", u.Namespace, w.kind, w.name), &o); err != nil {
			return false, fmt.Sprintf("site: %s/%s: %v", w.kind, w.name, err), err
		}
		c := o.Spec.Template.Spec.Containers
		if len(c) == 0 || !strings.HasSuffix(c[0].Image, ":"+version) {
			return false, fmt.Sprintf("site: %s/%s not yet at %s", w.kind, w.name, version), nil
		}
		want := int32(1)
		if o.Spec.Replicas != nil {
			want = *o.Spec.Replicas
		}
		if rolledOut && (o.Status.ObservedGeneration < o.Metadata.Generation || o.Status.UpdatedReplicas < want || o.Status.ReadyReplicas < want) {
			return false, fmt.Sprintf("site: %s/%s at %s, rolling out", w.kind, w.name, version), nil
		}
	}
	return true, "site: every workload at " + version + (map[bool]string{true: ", rolled out", false: ""})[rolledOut], nil
}
