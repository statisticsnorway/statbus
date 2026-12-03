// Package protoupgrade is a PROTOTYPE (task 3rpv14, owner decision
// 2026-12-02 13:15 "option a"): the commit-per-step upgrade sequence of the
// Kubernetes upgrader (cli/internal/k8s upgrade.go), run on a server with
// Docker Compose. It proves the shared sequence fits a server; it is not
// the server's upgrade path. `sb upgrade service` and its systemd unit are
// untouched, and nothing in them reaches this package: it is started only
// by the hidden `sb proto-upgrade` command, by hand.
//
// The steps, their names and the marker are the server upgrader's and the
// Kubernetes upgrader's: <project>/tmp/upgrade-in-progress.json
// (upgrade.UpgradeFlag), snapshots in $HOME/statbus-upgrade-snapshots
// (upgrade.PrepareSnapshotDir), the read-only window
// (upgrade.SetDatabaseReadOnly), sb migrate up (migrate.Up, self-exempt).
// Only "apply a desired state" is the server's own: docker compose stop and
// up for the services that should run, at the version the checkout and
// .env name. Docker is the desired state; there is no other state file.
//
// The handover is the server's: check out the target, put the target's ./sb in
// place, record Phase new-sb-swapped, exit 42; systemd starts the new ./sb,
// which resumes from the marker. A rollback is led by the new ./sb to its
// end and hands ./sb back to the old version last.
package protoupgrade

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
	"github.com/statisticsnorway/statbus/cli/internal/k8s"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
	"github.com/statisticsnorway/statbus/cli/internal/sbimage"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// Holder marks the marker as the prototype's.
const Holder = "proto-upgrader"

// ExitHandover asks systemd to start the new ./sb (RestartForceExitStatus=42).
const ExitHandover = 42

// AppServices are switched off first and on last; the proxy stays up to
// serve the maintenance page.
var AppServices = []string{"rest", "app", "worker"}

// Rollback progress, in UpgradeFlag.RollbackStep (as cli/internal/k8s).
const (
	rbOff     = "rollback-off"
	rbRestore = "rollback-restore"
	rbOn      = "rollback-on"
	rbDone    = "rollback-done"
)

// Upgrade runs the sequence in ProjDir (the statbus checkout).
type Upgrade struct {
	ProjDir string
	Home    string
	Log     io.Writer
}

func (u *Upgrade) logf(format string, a ...any) {
	fmt.Fprintf(u.Log, time.Now().UTC().Format("15:04:05 ")+format+"\n", a...)
}

// Run starts the upgrade to target, or resumes the one the marker records.
// It returns the process exit code: 0 done (or rolled back), ExitHandover to
// have systemd start the new ./sb, 1 on an error left for the operator.
func (u *Upgrade) Run(target string) int {
	f, err := upgrade.ReadFlagFile(u.ProjDir)
	if err != nil {
		u.logf("read marker: %v", err)
		return 1
	}
	if f != nil {
		if f.Holder != Holder {
			u.logf("marker held by %q, not the prototype; leaving it", f.Holder)
			return 1
		}
		u.logf("Resuming the upgrade %s -> %s (step %s)", f.Source, short(f.CommitSHA), f.Step)
		return u.resume(f)
	}
	if target == "" {
		u.logf("No upgrade in progress")
		return 0
	}
	return u.start(target)
}

func (u *Upgrade) start(target string) int {
	full, err := u.git("rev-parse", target+"^{commit}")
	if err != nil {
		if _, ferr := u.git("fetch", "-q", "origin", target); ferr != nil {
			u.logf("preflight: fetch %s: %v (nothing changed)", target, ferr)
			return 1
		}
		if full, err = u.git("rev-parse", target+"^{commit}"); err != nil {
			u.logf("preflight: %v (nothing changed)", err)
			return 1
		}
	}
	for _, svc := range []string{"db", "app", "worker", "proxy", "sb"} {
		ref := fmt.Sprintf("ghcr.io/statisticsnorway/statbus-%s:%s", svc, short(full))
		ok, err := k8s.ImageExists(ref)
		if err != nil || !ok {
			u.logf("preflight: image %s does not exist (%v); nothing changed", ref, err)
			return 1
		}
		u.logf("Preflight: %s exists", ref)
	}
	from, err := u.git("rev-parse", "HEAD")
	if err != nil {
		u.logf("%v", err)
		return 1
	}
	f := &upgrade.UpgradeFlag{CommitSHA: full, StartedAt: time.Now().UTC(), InvokedBy: "operator:proto-upgrade",
		Trigger: "operator", Holder: Holder, Source: short(from)}
	if err := u.writeMarker(f); err != nil {
		u.logf("%v", err)
		return 1
	}
	if err := u.maintenance(true); err != nil {
		u.logf("maintenance on: %v", err)
		_ = u.removeMarker()
		return 1
	}
	if err := u.readOnly(true); err != nil {
		u.logf("read-only window: %v", err)
		_ = u.maintenance(false)
		_ = u.removeMarker()
		return 1
	}
	u.logf("Maintenance page on, read-only window on")
	return u.resume(f)
}

func (u *Upgrade) resume(f *upgrade.UpgradeFlag) int {
	if f.Step == upgrade.StepRollback {
		return u.rollback(f)
	}
	if f.Phase != upgrade.PhaseNewSbSwapped {
		if err := u.preSwap(f); err != nil {
			return u.fail(f, err)
		}
		if err := u.handover(f); err != nil {
			return u.fail(f, err)
		}
		u.logf("Handover done: exit %d, systemd starts the new ./sb", ExitHandover)
		return ExitHandover
	}
	if err := u.postSwap(f); err != nil {
		return u.fail(f, err)
	}
	return 0
}

// Steps before the handover, recorded in the marker's Step so a resumed
// run knows which desired state it reached.
const (
	stepServicesOff = "services-off"
	stepDBOff       = "db-off"
	stepSnapshot    = "snapshot"
)

func (u *Upgrade) step(f *upgrade.UpgradeFlag, s string) error {
	f.Step = s
	u.logf("Step %s", s)
	return u.writeMarker(f)
}

func (u *Upgrade) preSwap(f *upgrade.UpgradeFlag) error {
	switch f.Step {
	case "":
		if err := u.step(f, stepServicesOff); err != nil {
			return err
		}
		fallthrough
	case stepServicesOff:
		if err := u.compose(append([]string{"stop"}, AppServices...)...); err != nil {
			return err
		}
		if err := u.step(f, stepDBOff); err != nil {
			return err
		}
		fallthrough
	case stepDBOff:
		if err := u.compose("stop", "db"); err != nil {
			return err
		}
		if err := u.step(f, stepSnapshot); err != nil {
			return err
		}
		fallthrough
	case stepSnapshot:
		began := time.Now()
		path, err := u.snapshot()
		if err != nil {
			return fmt.Errorf("snapshot: %w", err)
		}
		f.BackupPath = path
		u.logf("Snapshot of %s taken in %s at %s", f.Source, time.Since(began).Truncate(time.Second), path)
		return u.writeMarker(f)
	}
	return fmt.Errorf("pre-swap: unknown step %q", f.Step)
}

// handover: the target's checkout and ./sb, the marker says new-sb-swapped.
func (u *Upgrade) handover(f *upgrade.UpgradeFlag) error {
	if err := u.checkout(f.CommitSHA); err != nil {
		return err
	}
	if err := u.swapSb(f.CommitSHA); err != nil {
		return err
	}
	f.Phase = upgrade.PhaseNewSbSwapped
	f.Step = upgrade.StepDBUp
	if err := u.writeMarker(f); err != nil {
		return err
	}
	u.logf("Handover: checkout and ./sb at %s", short(f.CommitSHA))
	return nil
}

func (u *Upgrade) postSwap(f *upgrade.UpgradeFlag) error {
	switch f.Step {
	case upgrade.StepDBUp:
		if err := u.sb("config", "generate"); err != nil {
			return err
		}
		if err := u.compose("pull", "--quiet"); err != nil {
			return err
		}
		if err := u.compose("up", "-d", "db"); err != nil {
			return err
		}
		if err := u.waitDB(); err != nil {
			return err
		}
		if err := u.step(f, upgrade.StepMigrateUp); err != nil {
			return err
		}
		fallthrough
	case upgrade.StepMigrateUp:
		if err := migrate.Up(u.ProjDir, 0, true, true); err != nil {
			return fmt.Errorf("migrations of %s: %w", short(f.CommitSHA), err)
		}
		u.logf("Migrations of %s applied", short(f.CommitSHA))
		if err := u.step(f, upgrade.StepStartServices); err != nil {
			return err
		}
		fallthrough
	case upgrade.StepStartServices:
		if err := u.compose("up", "-d"); err != nil {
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
		if err := u.maintenance(false); err != nil {
			return err
		}
		if err := u.readOnly(false); err != nil {
			return err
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
		u.logf("Upgraded to %s", short(f.CommitSHA))
		return nil
	}
	return fmt.Errorf("post-swap: unknown step %q", f.Step)
}

func (u *Upgrade) fail(f *upgrade.UpgradeFlag, cause error) int {
	u.logf("Upgrade failed at step %s: %v", f.Step, cause)
	if f.OriginalError == "" {
		f.OriginalError = cause.Error()
	}
	f.Step, f.RollbackStep = upgrade.StepRollback, rbOff
	if err := u.writeMarker(f); err != nil {
		u.logf("%v", err)
		return 1
	}
	return u.rollback(f)
}

// rollback: everything off at the old version (this ./sb stays: it leads),
// restore, everything on, maintenance off, marker removed; last, ./sb back
// to the old version and exit 42 so systemd starts it (it finds no marker).
func (u *Upgrade) rollback(f *upgrade.UpgradeFlag) int {
	u.logf("Rolling back to %s (%s)", f.Source, f.RollbackStep)
	err := func() error {
		switch f.RollbackStep {
		case rbOff:
			if err := u.compose(append([]string{"stop", "db"}, AppServices...)...); err != nil {
				return err
			}
			if err := u.checkout(f.Source); err != nil {
				return err
			}
			f.RollbackStep = rbRestore
			if err := u.writeMarker(f); err != nil {
				return err
			}
			fallthrough
		case rbRestore:
			if f.BackupPath != "" {
				if err := u.restore(); err != nil {
					return err
				}
				u.logf("Snapshot restored")
			}
			f.RollbackStep = rbOn
			if err := u.writeMarker(f); err != nil {
				return err
			}
			fallthrough
		case rbOn:
			if err := u.sb("config", "generate"); err != nil {
				return err
			}
			if err := u.compose("up", "-d"); err != nil {
				return err
			}
			if err := u.waitDB(); err != nil {
				return err
			}
			f.RollbackStep = rbDone
			if err := u.writeMarker(f); err != nil {
				return err
			}
			fallthrough
		case rbDone:
			if err := u.maintenance(false); err != nil {
				return err
			}
			if err := u.readOnly(false); err != nil {
				return err
			}
			return u.removeMarker()
		}
		return fmt.Errorf("rollback: unknown step %q", f.RollbackStep)
	}()
	if err != nil {
		u.logf("Rollback stopped: %v (the marker records where; run again to resume)", err)
		return 1
	}
	u.logf("Rolled back to %s", f.Source)
	if err := u.swapSb(f.Source); err != nil {
		u.logf("./sb back to %s: %v", f.Source, err)
		return 1
	}
	return ExitHandover
}

// --- the server's "apply a desired state" ---

func (u *Upgrade) compose(args ...string) error {
	return u.run("docker", append([]string{"compose", "--profile", "all"}, args...)...)
}

func (u *Upgrade) sb(args ...string) error { return u.run(filepath.Join(u.ProjDir, "sb"), args...) }

func (u *Upgrade) run(name string, args ...string) error {
	cmd := exec.Command(name, args...)
	cmd.Dir = u.ProjDir
	cmd.Stdout, cmd.Stderr = u.Log, u.Log
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("%s %s: %w", name, strings.Join(args, " "), err)
	}
	return nil
}

func (u *Upgrade) git(args ...string) (string, error) {
	cmd := exec.Command("git", args...)
	cmd.Dir = u.ProjDir
	out, err := cmd.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("git %s: %v: %s", strings.Join(args, " "), err, strings.TrimSpace(string(out)))
	}
	return strings.TrimSpace(string(out)), nil
}

func (u *Upgrade) checkout(rev string) error {
	if _, err := u.git("rev-parse", "-q", "--verify", rev+"^{commit}"); err != nil {
		if _, err := u.git("fetch", "-q", "origin", rev); err != nil {
			return err
		}
	}
	_, err := u.git("checkout", "-q", "--detach", rev)
	return err
}

// swapSb puts the statbus-sb binary of rev at ./sb (the server's
// procurement, sbimage), keeping the running process's file intact: the
// new file is renamed over the old one.
func (u *Upgrade) swapSb(rev string) error {
	full, err := u.git("rev-parse", rev+"^{commit}")
	if err != nil {
		return err
	}
	tmp := filepath.Join(u.ProjDir, "sb.proto-new")
	_ = os.Remove(tmp)
	if err := sbimage.ProcureShort(u.ProjDir, short(full), full, tmp); err != nil {
		return fmt.Errorf("./sb of %s: %w", short(full), err)
	}
	return os.Rename(tmp, filepath.Join(u.ProjDir, "sb"))
}

func (u *Upgrade) env(key string) string {
	f, err := dotenv.Load(filepath.Join(u.ProjDir, ".env"))
	if err != nil {
		return ""
	}
	v, _ := f.Get(key)
	return v
}

// snapshot: the db volume (PGDATA is its root on a server) copied into the
// snapshot directory by a throwaway container, as the server upgrader does.
func (u *Upgrade) snapshot() (string, error) {
	root := upgrade.SnapshotRoot(u.Home)
	if err := os.MkdirAll(root, 0755); err != nil {
		return "", err
	}
	syncing, err := upgrade.PrepareSnapshotDir(root, nil)
	if err != nil {
		return "", err
	}
	vol := u.env("COMPOSE_INSTANCE_NAME") + "-db-data"
	sh := fmt.Sprintf("apk add --no-cache rsync >/dev/null 2>&1 && rsync -a --delete /source/ /backup/ && chown -R %d:%d /backup && sync", os.Getuid(), os.Getgid())
	if err := u.run("docker", "run", "--rm", "-v", vol+":/source:ro", "-v", syncing+":/backup", "alpine", "sh", "-c", sh); err != nil {
		return "", err
	}
	active := filepath.Join(root, upgrade.BackupActiveName)
	if err := os.Rename(syncing, active); err != nil {
		return "", err
	}
	return active, nil
}

func (u *Upgrade) restore() error {
	active := filepath.Join(upgrade.SnapshotRoot(u.Home), upgrade.BackupActiveName)
	if _, err := os.Stat(filepath.Join(active, "PG_VERSION")); err != nil {
		return fmt.Errorf("no complete snapshot at %s: %w", active, err)
	}
	vol := u.env("COMPOSE_INSTANCE_NAME") + "-db-data"
	return u.run("docker", "run", "--rm", "-v", active+":/source:ro", "-v", vol+":/data", "alpine", "sh", "-c",
		"apk add --no-cache rsync >/dev/null 2>&1 && rsync -a --delete /source/ /data/ && chown -R 999:999 /data && sync")
}

func (u *Upgrade) maintenance(on bool) error {
	path := filepath.Join(u.Home, "statbus-maintenance", "active")
	if on {
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			return err
		}
		return os.WriteFile(path, []byte("upgrade in progress\n"), 0644)
	}
	if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
		return err
	}
	return nil
}

func (u *Upgrade) conn(ctx context.Context) (*pgx.Conn, error) {
	dsn, err := migrate.AdminConnStr(u.ProjDir)
	if err != nil {
		return nil, err
	}
	c, err := pgx.Connect(ctx, dsn)
	if err != nil {
		return nil, err
	}
	if _, err := c.Exec(ctx, "SET default_transaction_read_only = off"); err != nil {
		c.Close(ctx)
		return nil, err
	}
	return c, nil
}

func (u *Upgrade) readOnly(on bool) error {
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	c, err := u.conn(ctx)
	if err != nil {
		return err
	}
	defer c.Close(ctx)
	_, err = upgrade.SetDatabaseReadOnly(ctx, c, on)
	return err
}

func (u *Upgrade) waitDB() error {
	deadline := time.Now().Add(5 * time.Minute)
	for {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		c, err := u.conn(ctx)
		if err == nil {
			c.Close(ctx)
			cancel()
			return nil
		}
		cancel()
		if time.Now().After(deadline) {
			return fmt.Errorf("database not up within 5m: %w", err)
		}
		time.Sleep(2 * time.Second)
	}
}

// health: PostgREST answers rpc/auth_status on its host binding, as the
// server's health gate.
func (u *Upgrade) health() error {
	url := fmt.Sprintf("http://%s/rpc/auth_status", u.env("REST_BIND_ADDRESS"))
	deadline := time.Now().Add(5 * time.Minute)
	for {
		resp, err := (&http.Client{Timeout: 10 * time.Second}).Post(url, "application/json", strings.NewReader("{}"))
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				u.logf("Health: PostgREST answers")
				return nil
			}
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("health check %s: no 200 within 5m (%v)", url, err)
		}
		time.Sleep(3 * time.Second)
	}
}

func (u *Upgrade) markerPath() string { return upgrade.FlagFilePath(u.ProjDir) }

func (u *Upgrade) writeMarker(f *upgrade.UpgradeFlag) error {
	b, err := json.MarshalIndent(f, "", "  ")
	if err != nil {
		return err
	}
	path := u.markerPath()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		return err
	}
	tmp := path + ".proto-tmp"
	if err := os.WriteFile(tmp, append(b, '\n'), 0644); err != nil {
		return err
	}
	fh, err := os.Open(tmp)
	if err == nil {
		_ = fh.Sync()
		fh.Close()
	}
	return os.Rename(tmp, path)
}

func (u *Upgrade) removeMarker() error {
	if err := os.Remove(u.markerPath()); err != nil && !os.IsNotExist(err) {
		return err
	}
	return nil
}

func short(s string) string {
	if len(s) > 8 {
		return s[:8]
	}
	return s
}
