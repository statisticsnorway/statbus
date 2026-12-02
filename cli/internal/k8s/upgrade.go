package k8s

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// Upgrade moves a Kubernetes site to a new StatBus version through its site
// repository (design sheet 9c, D6). It runs inside the cluster as a Job of
// the target version's db image, so the code that upgrades is the code of
// the version being installed, as on a standalone server.
//
// Order, and why:
//  1. Preflight: every image of the target exists. A missing image would
//     replace pods that never start (failure test F-i); nothing has changed
//     yet, so a refusal leaves the site as it was.
//  2. Maintenance: Caddy serves the maintenance page (marker file, see
//     Maintenance), so users see why the site pauses instead of errors.
//  3. Snapshot: sb db supervise copies the stopped data directory. The
//     snapshot is the way back if the target's migrations fail.
//  4. Commit: values-site.yaml gets the target version, pushed to the site
//     repository (rebase and retry on a concurrent human push). This is
//     the one change; the GitOps tool rolls it out.
//  5. Converge: wait until the GitOps tool reports the commit applied and
//     healthy, and the migrate Job of the target has succeeded.
//  6. Normal: the marker is cleared and the site answers normally.
//
// On a failure after the commit, Rollback reverts the commit, ends a stuck
// sync, replaces pods that a StatefulSet will not replace by itself,
// restores the snapshot and waits for the old version to be healthy again.
type Upgrade struct {
	Kube      *Kube
	Namespace string
	Target    string // commitShort to run
	Repo      string // site repository URL (ssh://...)
	RepoDir   string // working clone
	GitOps    GitOps
	Images    []string // every image ref the target runs
	Super     Supervisor
	Maint     Maintenance
	Timeout   time.Duration
	Log       io.Writer
	// ChartFrom writes the chart of version into repo/chart. The upgrader
	// runs from the target's image, which carries its chart, so the version
	// and the chart change in one commit. For a rollback to the version
	// before, the chart comes back from Git history instead (nil here for
	// that call is not possible; see Rollback).
	ChartFrom func(version, repo string) error

	upgradeRev string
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
}

func (u *Upgrade) logf(format string, a ...any) {
	fmt.Fprintf(u.Log, time.Now().UTC().Format("15:04:05 ")+format+"\n", a...)
}

// Run performs the upgrade and rolls back on failure after the commit.
func (u *Upgrade) Run() error {
	u.logf("Upgrade of namespace %s to %s", u.Namespace, u.Target)
	for _, ref := range u.Images {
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
	// missing chart is found here, not after the maintenance page is on.
	if u.ChartFrom != nil {
		if err := u.ChartFrom(u.Target, filepath.Join(os.TempDir(), "chart-check")); err != nil {
			return fmt.Errorf("chart of %s: %w (nothing changed)", u.Target, err)
		}
	}
	from, err := CommitShort(u.RepoDir)
	if err != nil {
		return err
	}
	// A run that died during its rollback left the revert commit, but the
	// snapshot may not be restored and the maintenance page may be on.
	// Finish that rollback; never take a new snapshot over the one it
	// restores from (the data after a failed migration is not a snapshot).
	// The maintenance page is the rollback's last step to clear, so a
	// finished rollback (maintenance off) followed by a new attempt at the
	// same version is a new upgrade, never a second restore.
	if subject, err := u.git("log", "-1", "--format=%s", "-G^commitShort:", "--", ValuesFile); err == nil &&
		strings.HasPrefix(subject, "rollback "+u.Target+" -> ") && u.Maint.IsOn() {
		prev := strings.TrimPrefix(subject, "rollback "+u.Target+" -> ")
		u.logf("The site repository records an unfinished rollback of %s to %s; finishing it", u.Target, prev)
		head, err := u.git("rev-parse", "HEAD")
		if err != nil {
			return err
		}
		if err := u.finishRollback(head, prev); err != nil {
			return fmt.Errorf("finishing the rollback to %s: %w", prev, err)
		}
		return fmt.Errorf("upgrade to %s failed earlier and was rolled back to %s", u.Target, prev)
	}
	if from == u.Target {
		// Re-running the upgrader is the one recovery lever, as re-running
		// ./sb install is on a server. An earlier run may have died after
		// its commit: the site repository already names the target, the
		// maintenance page may still be on. Finish that run: wait for the
		// target to be applied and migrated, and on failure roll back to
		// the version before the commit, with the snapshot it took.
		head, err := u.git("rev-parse", "HEAD")
		if err != nil {
			return err
		}
		u.logf("Site repository already names %s (at %.8s); finishing that upgrade", u.Target, head)
		if err := u.converge(head); err != nil {
			rev, prev, perr := u.lastVersionChange()
			if perr != nil {
				return fmt.Errorf("upgrade to %s did not converge (%v) and the version before it is unknown: %w", u.Target, err, perr)
			}
			u.upgradeRev = rev
			if rbErr := u.Rollback(prev); rbErr != nil {
				return fmt.Errorf("upgrade failed (%v) and rollback failed: %w", err, rbErr)
			}
			return fmt.Errorf("upgrade to %s failed and was rolled back to %s: %w", u.Target, prev, err)
		}
		if err := u.Maint.Off(); err != nil {
			return fmt.Errorf("normal page: %w", err)
		}
		u.logf("Site runs %s", u.Target)
		return nil
	}
	if err := u.Maint.On(); err != nil {
		return fmt.Errorf("maintenance page: %w (nothing changed)", err)
	}
	u.logf("Maintenance page on")
	snap, err := u.Super.Snapshot()
	if err != nil {
		_ = u.Maint.Off()
		return fmt.Errorf("snapshot: %w (nothing changed)", err)
	}
	u.logf("Snapshot of %s taken in %ds at %s", from, snap.Seconds, snap.Path)
	rev, err := u.commitVersion(u.Target, fmt.Sprintf("upgrade %s -> %s", from, u.Target))
	if err != nil {
		_ = u.Maint.Off()
		return fmt.Errorf("commit: %w (nothing changed)", err)
	}
	u.upgradeRev = rev
	u.logf("Committed %s as %s", u.Target, rev)
	if err := u.converge(rev); err != nil {
		u.logf("Upgrade failed: %v", err)
		if rbErr := u.Rollback(from); rbErr != nil {
			return fmt.Errorf("upgrade failed (%v) and rollback failed: %w", err, rbErr)
		}
		return fmt.Errorf("upgrade to %s failed and was rolled back to %s: %w", u.Target, from, err)
	}
	if err := u.Maint.Off(); err != nil {
		return fmt.Errorf("normal page after upgrade: %w", err)
	}
	u.logf("Upgraded to %s", u.Target)
	return nil
}

// Rollback returns the site to version from with the data of the snapshot.
func (u *Upgrade) Rollback(from string) error {
	u.logf("Rolling back to %s", from)
	if err := u.GitOps.Unstick(); err != nil {
		u.logf("Ending the stuck sync: %v (continuing)", err)
	}
	rev, err := u.revert(fmt.Sprintf("rollback %s -> %s", u.Target, from))
	if err != nil {
		return fmt.Errorf("revert commit: %w", err)
	}
	u.logf("Committed %s as %s", from, rev)
	return u.finishRollback(rev, from)
}

// finishRollback brings the site back to version from at revert commit rev:
// applied, the snapshot restored, the maintenance page off. Each step is
// safe to repeat, so a re-run upgrader can call it after a run died here.
func (u *Upgrade) finishRollback(rev, from string) error {
	_ = u.GitOps.Refresh()
	// A StatefulSet with OrderedReady replaces a pod only once it was Ready,
	// so a db pod stuck on a broken image stays broken (F-i). Delete it; the
	// StatefulSet recreates it from the reverted template.
	if err := u.replaceUnready("db-0"); err != nil {
		u.logf("Replacing db-0: %v (continuing)", err)
	}
	if err := u.waitApplied(rev); err != nil {
		return err
	}
	if err := u.Super.WaitReachable(5 * time.Minute); err != nil {
		return err
	}
	res, err := u.Super.Restore()
	if err != nil {
		return fmt.Errorf("restore snapshot: %w", err)
	}
	u.logf("Snapshot restored in %ds", res.Seconds)
	if err := u.Maint.Off(); err != nil {
		return fmt.Errorf("normal page after rollback: %w", err)
	}
	u.logf("Rolled back to %s", from)
	return nil
}

// converge waits until the GitOps tool has applied rev and the target's
// migrate Job has succeeded. The Job is watched from the start: on Argo CD
// it is a Sync hook, so a failing migration keeps the sync from ever being
// reported applied, and only the Job tells.
func (u *Upgrade) converge(rev string) error {
	_ = u.GitOps.Refresh()
	job := "migrate-" + u.Target
	deadline := time.Now().Add(u.Timeout)
	applied, migrated := false, false
	last := ""
	for {
		if !applied {
			ok, state, err := u.GitOps.Applied(rev)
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

func (u *Upgrade) waitApplied(rev string) error {
	_ = u.GitOps.Refresh()
	deadline := time.Now().Add(u.Timeout)
	last := ""
	for {
		ok, state, err := u.GitOps.Applied(rev)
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

// Supervisor is the client of sb db supervise in the db pod.
type Supervisor struct {
	URL   string
	Token string
}

type superResult struct {
	Path    string `json:"path"`
	Seconds int    `json:"seconds"`
	Error   string `json:"error"`
}

func (s Supervisor) call(method, path string) (superResult, error) {
	req, _ := http.NewRequest(method, s.URL+path, nil)
	req.Header.Set("Authorization", "Bearer "+s.Token)
	resp, err := (&http.Client{Timeout: 60 * time.Minute}).Do(req)
	if err != nil {
		return superResult{}, err
	}
	defer resp.Body.Close()
	var r superResult
	_ = json.NewDecoder(resp.Body).Decode(&r)
	if resp.StatusCode != 200 {
		return r, fmt.Errorf("supervisor %s: HTTP %d: %s", path, resp.StatusCode, r.Error)
	}
	return r, nil
}

func (s Supervisor) Snapshot() (superResult, error) { return s.call("POST", "/snapshot") }
func (s Supervisor) Restore() (superResult, error)  { return s.call("POST", "/restore") }

// WaitReachable waits for the supervisor of a (re)started db pod.
func (s Supervisor) WaitReachable(limit time.Duration) error {
	deadline := time.Now().Add(limit)
	for {
		if _, err := s.call("GET", "/status"); err == nil {
			return nil
		} else if time.Now().After(deadline) {
			return fmt.Errorf("db supervisor not reachable within %s: %w", limit, err)
		}
		time.Sleep(3 * time.Second)
	}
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
