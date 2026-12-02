package k8s

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// Upgrade moves a Kubernetes site to a new StatBus version (task 3rpv14,
// owner decision D6 of 2026-12-02): every runtime state change of an upgrade
// is a commit to the site repository, which the GitOps tool applies. The
// steps and their names are the server upgrader's (doc/upgrade-timeline.md,
// cli/internal/upgrade); only "apply this desired state" differs: here a
// commit, a push, a refresh and a wait until the cluster shows it.
//
// The upgrader runs in the upgrader pod, the Kubernetes counterpart of the
// server host: the db image of a version, on the node of the db's data
// volume, which it mounts whole (pgdata/ for PostgreSQL, statbus-tmp/ at
// /statbus/tmp for the upgrade marker) with the snapshot volume at the
// server's snapshot root. It is never switched off; the db follows it.
//
//	preflight          every image and the chart of the target exist
//	maintenance on     and the read-only window (the server's step 3)
//	services-off       commit running.{rest,app,worker}=false, wait
//	db-off             commit running.db=false, wait for the pod to go
//	snapshot           copy pgdata/ (PostgreSQL is not running)
//	handover              commit commitShort and chart of the target, still
//	                   off: the new version's upgrader pod takes over and
//	                   resumes from the marker (Phase new-sb-swapped)
//	db-up              commit running.db=true, wait ready
//	migrate-up         sb migrate up in this pod (self-exempt from the
//	                   read-only window, as the server's step 11)
//	start-services     commit running.*=true, wait ready
//	health-check       the site answers through the proxy
//	maintenance-off    page off, window lifted
//	complete           marker removed
//
// A failure after the snapshot rolls back, led by the new upgrader to the
// end (as the server's new binary leads its rollback): one commit puts the
// old version back with everything off but keeps upgrader.version at the
// new one; the restore copies pgdata/ back; a last commit switches
// everything on and hands the upgrader back to the old version.
type Upgrade struct {
	Kube      *Kube
	Namespace string
	Target    string // commitShort to run (Run only)
	Repo      string // site repository URL (ssh://...)
	RepoDir   string // working clone
	GitOps    GitOps
	Images    func(version string) []string // every image ref a version runs
	ProjDir   string                        // /statbus: holds tmp/ (the marker) and migrations
	DataDir   string                        // the data volume: pgdata/ and statbus-tmp/
	Home      string                        // $HOME: snapshots at upgrade.SnapshotRoot(Home)
	Maint     Maintenance
	Timeout   time.Duration
	Log       io.Writer
	// ChartFrom writes the chart of version into dir/chart.
	ChartFrom func(version, dir string) error
	// Migrate applies the pending migrations of this image (sb migrate up).
	Migrate func() error
	// DB opens an admin session to the site's database, exempt from the
	// read-only window.
	DB func(ctx context.Context) (*pgx.Conn, error)

	noGrant bool // the GitOps object answered 403; logged once
}

// HolderK8sUpgrader marks the marker as written by the Kubernetes upgrader.
const HolderK8sUpgrader = "k8s-upgrader"

// Steps before the handover. A server records them by Phase; the Kubernetes
// upgrader needs to know which commit it reached.
const (
	StepServicesOff = "services-off"
	StepDBOff       = "db-off"
	StepSnapshot    = "snapshot"
)

// AppServices are switched off first and on last; the proxy stays on to
// serve the maintenance page.
var AppServices = []string{"rest", "app", "worker"}

// PGDataDir is PostgreSQL's directory on the data volume (PGDATA in db.yaml).
func (u *Upgrade) PGDataDir() string { return filepath.Join(u.DataDir, "pgdata") }

func (u *Upgrade) snapshotRoot() string { return upgrade.SnapshotRoot(u.Home) }

func (u *Upgrade) markerPath() string { return upgrade.FlagFilePath(u.ProjDir) }

func (u *Upgrade) readMarker() (*upgrade.UpgradeFlag, error) { return upgrade.ReadFlagFile(u.ProjDir) }

// writeMarker writes the marker atomically and durably: one upgrader pod at
// a time (Deployment strategy Recreate), so no lock is needed.
func (u *Upgrade) writeMarker(f upgrade.UpgradeFlag) error {
	b, err := jsonIndent(f)
	if err != nil {
		return err
	}
	return writeDurable(u.markerPath(), b)
}

func (u *Upgrade) step(f *upgrade.UpgradeFlag, step string) error {
	f.Step = step
	u.logf("Step %s", step)
	return u.writeMarker(*f)
}

func (u *Upgrade) removeMarker() error {
	if err := os.Remove(u.markerPath()); err != nil && !os.IsNotExist(err) {
		return err
	}
	return syncDir(filepath.Dir(u.markerPath()))
}

func (u *Upgrade) logf(format string, a ...any) {
	fmt.Fprintf(u.Log, time.Now().UTC().Format("15:04:05 ")+format+"\n", a...)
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
	// healthy, so the next commit can be applied.
	Unstick() error
}

// ErrInProgress means an earlier upgrade is not finished; the upgrader pod
// finishes it when it starts.
var ErrInProgress = errors.New("an upgrade is in progress")

// Run starts the upgrade to u.Target and carries it as far as this pod
// lives: the handover commit replaces the pod, and the next one's Resume goes
// on from the marker.
func (u *Upgrade) Run() error {
	u.logf("Upgrade of namespace %s to %s", u.Namespace, u.Target)
	if f, err := u.readMarker(); err != nil {
		return err
	} else if f != nil {
		return fmt.Errorf("%w (to %.8s, step %s); the upgrader pod finishes it when it starts", ErrInProgress, f.CommitSHA, f.Step)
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
	f := upgrade.UpgradeFlag{
		CommitSHA: u.Target, StartedAt: time.Now().UTC(), InvokedBy: "operator:kubectl",
		Trigger: "operator", Holder: HolderK8sUpgrader, Source: from,
	}
	if err := u.writeMarker(f); err != nil {
		return err
	}
	if err := u.Maint.On(); err != nil {
		_ = u.removeMarker()
		return fmt.Errorf("maintenance page: %w (nothing changed)", err)
	}
	u.logf("Maintenance page on")
	if err := u.readOnly(true); err != nil {
		_ = u.Maint.Off()
		_ = u.removeMarker()
		return fmt.Errorf("read-only window: %w (nothing changed)", err)
	}
	u.logf("Read-only window on")
	return u.forward(&f)
}

// forward carries the upgrade on from f.Step, on either side of the handover.
func (u *Upgrade) forward(f *upgrade.UpgradeFlag) error {
	if f.Phase != upgrade.PhaseNewSbSwapped {
		if err := u.preSwap(f); err != nil {
			return u.fail(f, err)
		}
		if err := u.handover(f); err != nil {
			return u.fail(f, err)
		}
		// The handover replaces this pod; a newer one may be resuming already.
		// This one carries on as long as it lives, as Run did before.
	}
	if err := u.postSwap(f); err != nil {
		return u.fail(f, err)
	}
	return nil
}

func (u *Upgrade) preSwap(f *upgrade.UpgradeFlag) error {
	switch f.Step {
	case "":
		if err := u.step(f, StepServicesOff); err != nil {
			return err
		}
		fallthrough
	case StepServicesOff:
		if err := u.apply(f, "switch application services off", func() error { return u.setRunning(AppServices, false) }, u.waitRunning(AppServices, false)); err != nil {
			return err
		}
		if err := u.step(f, StepDBOff); err != nil {
			return err
		}
		fallthrough
	case StepDBOff:
		if err := u.apply(f, "switch db off", func() error { return u.setRunning([]string{"db"}, false) }, u.waitRunning([]string{"db"}, false)); err != nil {
			return err
		}
		if err := u.step(f, StepSnapshot); err != nil {
			return err
		}
		fallthrough
	case StepSnapshot:
		began := time.Now()
		path, err := u.snapshot()
		if err != nil {
			return fmt.Errorf("snapshot: %w", err)
		}
		f.BackupPath = path
		u.logf("Snapshot of %s taken in %s at %s", f.Source, time.Since(began).Truncate(time.Second), path)
		return u.writeMarker(*f)
	}
	return fmt.Errorf("pre-swap: unknown step %q", f.Step)
}

// handover commits the target's version and chart with everything still off;
// the marker says new-sb-swapped first, so whichever upgrader runs next
// goes on with the post-swap steps.
func (u *Upgrade) handover(f *upgrade.UpgradeFlag) error {
	f.Phase = upgrade.PhaseNewSbSwapped
	f.Step = upgrade.StepDBUp
	if err := u.writeMarker(*f); err != nil {
		return err
	}
	rev, err := u.commit(fmt.Sprintf("upgrade %s -> %s: handover", f.Source, f.CommitSHA), func() error {
		if err := SetCommitShort(u.RepoDir, f.CommitSHA); err != nil {
			return err
		}
		return u.ChartFrom(f.CommitSHA, u.RepoDir)
	})
	if err != nil {
		return err
	}
	u.logf("Committed %s as %s", f.CommitSHA, rev)
	return nil
}

func (u *Upgrade) postSwap(f *upgrade.UpgradeFlag) error {
	switch f.Step {
	case upgrade.StepDBUp:
		if err := u.apply(f, "switch db on", func() error { return u.setRunning([]string{"db"}, true) }, u.waitRunning([]string{"db"}, true)); err != nil {
			return err
		}
		if err := u.step(f, upgrade.StepMigrateUp); err != nil {
			return err
		}
		fallthrough
	case upgrade.StepMigrateUp:
		if err := u.Migrate(); err != nil {
			return fmt.Errorf("migrations of %s: %w", f.CommitSHA, err)
		}
		u.logf("Migrations of %s applied", f.CommitSHA)
		if err := u.step(f, upgrade.StepStartServices); err != nil {
			return err
		}
		fallthrough
	case upgrade.StepStartServices:
		if err := u.apply(f, "switch application services on", func() error { return u.setRunning(AppServices, true) }, u.waitRunning(AppServices, true)); err != nil {
			return err
		}
		if err := u.step(f, upgrade.StepHealthCheck); err != nil {
			return err
		}
		fallthrough
	case upgrade.StepHealthCheck:
		if err := u.health(); err != nil {
			return err
		}
		if err := u.step(f, upgrade.StepMaintenanceOff); err != nil {
			return err
		}
		fallthrough
	case upgrade.StepMaintenanceOff:
		if err := u.Maint.Off(); err != nil {
			return fmt.Errorf("maintenance page off: %w", err)
		}
		if err := u.readOnly(false); err != nil {
			return fmt.Errorf("lift the read-only window: %w", err)
		}
		u.logf("Maintenance page off, read-only window lifted")
		if err := u.step(f, upgrade.StepComplete); err != nil {
			return err
		}
		fallthrough
	case upgrade.StepComplete:
		if err := u.removeMarker(); err != nil {
			return err
		}
		u.logf("Upgraded to %s", f.CommitSHA)
		return nil
	}
	return fmt.Errorf("post-swap: unknown step %q", f.Step)
}

// fail rolls back when a snapshot exists (data may have changed since);
// before it nothing changed but the switches, which the rollback's last
// commit puts back too.
func (u *Upgrade) fail(f *upgrade.UpgradeFlag, cause error) error {
	u.logf("Upgrade failed at step %s: %v", f.Step, cause)
	if f.OriginalError == "" {
		f.OriginalError = cause.Error()
	}
	if err := u.Rollback(f); err != nil {
		return fmt.Errorf("upgrade failed (%v) and rollback failed: %w", cause, err)
	}
	return fmt.Errorf("upgrade to %s failed and was rolled back to %s: %w", f.CommitSHA, f.Source, cause)
}

// Rollback returns the site to f.Source. Steps, recorded in RollbackStep so
// a resuming pod continues: old version with everything off, the upgrader
// pinned to its own version (upgraderVersion: the newer upgrader leads the
// rollback to its end, as the server's new binary does); restore when a
// snapshot was taken; everything on; maintenance off and the marker
// removed; then a last commit hands the upgrader back to the old version.
func (u *Upgrade) Rollback(f *upgrade.UpgradeFlag) error {
	if f.Step != upgrade.StepRollback {
		f.Step = upgrade.StepRollback
		f.RollbackStep = rbOff
		if err := u.writeMarker(*f); err != nil {
			return err
		}
	}
	u.logf("Rolling back to %s (%s)", f.Source, f.RollbackStep)
	// A sync stuck on the failed desired state (an image that never starts)
	// would keep the tool from taking the rollback's commit.
	u.unstick()
	switch f.RollbackStep {
	case rbOff:
		if err := u.apply(f, "rollback: old version, everything off", func() error {
			if err := SetCommitShort(u.RepoDir, f.Source); err != nil {
				return err
			}
			if err := SetValue(u.RepoDir, "upgraderVersion", u.selfVersion(f)); err != nil {
				return err
			}
			if err := u.ChartFrom(f.Source, u.RepoDir); err != nil {
				return err
			}
			return u.setRunning(append([]string{"db"}, AppServices...), false)
		}, u.waitRunning(append([]string{"db"}, AppServices...), false)); err != nil {
			return err
		}
		f.RollbackStep = rbRestore
		if err := u.writeMarker(*f); err != nil {
			return err
		}
		fallthrough
	case rbRestore:
		if f.BackupPath != "" {
			began := time.Now()
			if err := u.restore(); err != nil {
				return fmt.Errorf("restore: %w", err)
			}
			u.logf("Snapshot restored in %s", time.Since(began).Truncate(time.Second))
		}
		f.RollbackStep = rbOn
		if err := u.writeMarker(*f); err != nil {
			return err
		}
		fallthrough
	case rbOn:
		if err := u.apply(f, "rollback: everything on at "+f.Source, func() error {
			return u.setRunning(append([]string{"db"}, AppServices...), true)
		}, u.waitRunning(append([]string{"db"}, AppServices...), true)); err != nil {
			return err
		}
		f.RollbackStep = rbDone
		if err := u.writeMarker(*f); err != nil {
			return err
		}
		fallthrough
	case rbDone:
		if err := u.Maint.Off(); err != nil {
			return fmt.Errorf("maintenance page off after rollback: %w", err)
		}
		if err := u.readOnly(false); err != nil {
			return fmt.Errorf("lift the read-only window after rollback: %w", err)
		}
		if err := u.removeMarker(); err != nil {
			return err
		}
		u.logf("Rolled back to %s", f.Source)
		// Last: hand the upgrader back to the old version. The marker is
		// gone, so that upgrader starts with nothing to finish, whatever
		// version it is.
		if _, err := u.commit(fmt.Sprintf("rollback %s -> %s: upgrader back to %s", f.CommitSHA, f.Source, f.Source), func() error {
			return RemoveValue(u.RepoDir, "upgraderVersion")
		}); err != nil {
			u.logf("Handing the upgrader back to %s: %v (the site runs %s; retry with a commit removing upgraderVersion)", f.Source, err, f.Source)
		}
		return nil
	}
	return fmt.Errorf("rollback: unknown step %q", f.RollbackStep)
}

// Rollback progress, in the marker's RollbackStep field while Step is
// rollback (the server keeps its rollback state in the same field family).
const (
	rbOff     = "rollback-off"
	rbRestore = "rollback-restore"
	rbOn      = "rollback-on"
	rbDone    = "rollback-done"
)

// selfVersion is the version this upgrader pod runs: the target once the
// handover was committed, the source before it.
func (u *Upgrade) selfVersion(f *upgrade.UpgradeFlag) string {
	if f.Phase == upgrade.PhaseNewSbSwapped {
		return f.CommitSHA
	}
	return f.Source
}

// Resume finishes what the marker records. Every upgrader pod calls it at
// start, as a server's sb finishes an interrupted upgrade from its marker.
func (u *Upgrade) Resume() error {
	f, err := u.readMarker()
	if err != nil || f == nil {
		return err
	}
	if f.Holder != HolderK8sUpgrader {
		return fmt.Errorf("%s is held by %q, not the Kubernetes upgrader", u.markerPath(), f.Holder)
	}
	u.logf("Resuming the upgrade %s -> %s (step %s)", f.Source, f.CommitSHA, f.Step)
	if err := u.clone(); err != nil {
		return fmt.Errorf("clone site repository: %w", err)
	}
	u.Target = f.CommitSHA
	if f.Step == upgrade.StepRollback {
		return u.Rollback(f)
	}
	if f.Step == "" {
		// Died before the first switch: nothing changed but maintenance.
		_ = u.readOnly(false)
		if err := u.Maint.Off(); err != nil {
			return err
		}
		return u.removeMarker()
	}
	return u.forward(f)
}

// apply commits a desired state and waits until the cluster shows it.
func (u *Upgrade) apply(f *upgrade.UpgradeFlag, what string, change func() error, done func() (bool, string, error)) error {
	rev, err := u.commit(fmt.Sprintf("upgrade %s -> %s: %s", f.Source, f.CommitSHA, what), change)
	if err != nil {
		return fmt.Errorf("%s: %w", what, err)
	}
	if rev != "" {
		u.logf("Committed %q as %.8s", what, rev)
	}
	return u.wait(what, done)
}

// wait polls done until it holds, refreshing and ending a stuck sync while
// it waits (with the grant; without it the tool's own poll takes the push).
func (u *Upgrade) wait(what string, done func() (bool, string, error)) error {
	deadline := time.Now().Add(u.Timeout)
	last, n := "", 0
	for {
		ok, state, err := done()
		if err == nil && ok {
			u.logf("Applied: %s", what)
			return nil
		}
		if state != last {
			u.logf("Waiting: %s: %s", what, state)
			last = state
		}
		if n++; n%6 == 0 {
			u.refresh()
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("%s: not applied within %s (last: %s %v)", what, u.Timeout, state, err)
		}
		time.Sleep(5 * time.Second)
	}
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
// when on, all replicas updated and ready at the repository's version;
// off means no pod of it is left.
func (u *Upgrade) waitRunning(services []string, on bool) func() (bool, string, error) {
	return func() (bool, string, error) {
		version, err := CommitShort(u.RepoDir)
		if err != nil {
			return false, "", err
		}
		for _, s := range services {
			ok, state, err := u.workloadIs(s, on, version)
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

func (u *Upgrade) workloadIs(svc string, on bool, version string) (bool, string, error) {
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
	if o.Status.UpdatedReplicas < want || o.Status.ReadyReplicas < want || o.Status.Replicas != want {
		return false, fmt.Sprintf("%s: %d/%d ready", svc, o.Status.ReadyReplicas, want), nil
	}
	return true, "", nil
}

// snapshot copies pgdata/ into the server's snapshot layout: the active
// snapshot moves aside as the incremental base, rsync, fsync, publish.
func (u *Upgrade) snapshot() (string, error) {
	root := u.snapshotRoot()
	if err := os.MkdirAll(root, 0700); err != nil {
		return "", err
	}
	syncing, err := upgrade.PrepareSnapshotDir(root, nil)
	if err != nil {
		return "", err
	}
	if err := rsync(u.PGDataDir()+"/", syncing+"/"); err != nil {
		return "", err
	}
	if err := syncFS(); err != nil {
		return "", err
	}
	active := filepath.Join(root, upgrade.BackupActiveName)
	if err := os.Rename(syncing, active); err != nil {
		return "", err
	}
	return active, syncDir(root)
}

// restore makes pgdata/ equal to the active snapshot. It touches pgdata/
// only: statbus-tmp/ (the marker) lives beside it on the same volume.
func (u *Upgrade) restore() error {
	active := filepath.Join(u.snapshotRoot(), upgrade.BackupActiveName)
	if _, err := os.Stat(filepath.Join(active, "PG_VERSION")); err != nil {
		return fmt.Errorf("no complete snapshot at %s: %w", active, err)
	}
	if err := rsync(active+"/", u.PGDataDir()+"/"); err != nil {
		return err
	}
	return syncFS()
}

// readOnly sets the read-only upgrade window (the server's step 3). The
// session exempts itself, as the server's sessions do.
func (u *Upgrade) readOnly(on bool) error {
	if u.DB == nil {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	conn, err := u.DB(ctx)
	if err != nil {
		return err
	}
	defer conn.Close(ctx)
	_, err = upgrade.SetDatabaseReadOnly(ctx, conn, on)
	return err
}

// health is the server's app health gate: PostgREST answers rpc/auth_status
// (no session needed). It asks the rest Service directly, because the
// proxy still serves the maintenance page on every route.
func (u *Upgrade) health() error {
	deadline := time.Now().Add(5 * time.Minute)
	for {
		code, err := u.restReady()
		if err == nil && code == http.StatusOK {
			u.logf("Health: PostgREST answers")
			return nil
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("health check: PostgREST did not answer within 5m (last %d %v)", code, err)
		}
		time.Sleep(5 * time.Second)
	}
}

func (u *Upgrade) restReady() (int, error) {
	resp, err := (&http.Client{Timeout: 10 * time.Second}).Post("http://rest:3000/rpc/auth_status", "application/json", strings.NewReader("{}"))
	if err != nil {
		return 0, err
	}
	resp.Body.Close()
	return resp.StatusCode, nil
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
			return u.git("rev-parse", "HEAD")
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

func (u *Upgrade) unstick() {
	if err := u.GitOps.Unstick(); forbidden(err) {
		u.noteNoGrant()
	} else if err != nil {
		u.logf("Ending the stuck sync: %v (continuing)", err)
	}
}

func jsonIndent(v any) ([]byte, error) {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return nil, err
	}
	return append(b, '\n'), nil
}

// writeDurable writes path through a temporary file, fsyncs it and its
// directory, and renames it into place: a reader sees the old or the new
// marker, never a part.
func writeDurable(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		return err
	}
	return syncDir(filepath.Dir(path))
}

func syncDir(dir string) error {
	d, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Sync()
}

func rsync(src, dst string) error {
	out, err := exec.Command("rsync", "-a", "--delete", src, dst).CombinedOutput()
	if err != nil {
		return fmt.Errorf("rsync %s %s: %v: %s", src, dst, err, strings.TrimSpace(string(out)))
	}
	return nil
}

func syncFS() error {
	if out, err := exec.Command("sync").CombinedOutput(); err != nil {
		return fmt.Errorf("sync: %v: %s", err, out)
	}
	return nil
}
