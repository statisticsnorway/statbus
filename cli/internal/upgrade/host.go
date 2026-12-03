package upgrade

import (
	"context"
	"fmt"
	"io"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/config"

	"github.com/jackc/pgx/v5"
)

// Host is what the upgrader asks of the machine it runs on, beside the
// containers Runtime drives (ticket c1b7dx step 3, S3.4): the supervisor
// that restarts it (systemd on a server, the pod's restart policy on
// Kubernetes) and how that supervisor is configured.
//
// The server implementation (serverHost) makes exactly the calls the upgrader
// made before Host existed. A Kubernetes implementation logs one line per
// method saying what the platform does instead, so a skipped step is visible.
//
// On both platforms the upgrade states, the marker, the rollback decisions
// and the database work are one code path. The StatBus clone a Host keeps
// serves discovery and commit signature verification only: migrations always
// come from the running program's own tree (the image is built from that
// commit), never from the clone.
//
// The install holder (the upgrade flag and its flock under the project
// directory's tmp/) needs no Host method: in the pod tmp/ is the data
// volume's statbus-tmp/, and flock works there as on a server (ext4 on
// local-path and Ceph RBD volumes).
type Host interface {
	// TakeNotify claims the supervisor's notify channel for this process,
	// so the children it starts do not inherit it.
	TakeNotify()
	// Notify sends a supervisor state ("READY=1", "WATCHDOG=1").
	Notify(state string)
	// AnnounceFloor reports at start whether the supervisor's configuration
	// of the upgrader is below the shipped floor (STATBUS-308).
	AnnounceFloor()
	// AnnounceFloorIfChanged reports only a change of that state.
	AnnounceFloorIfChanged()
	// StampFloor publishes that state to public.system_info for the admin
	// page, with the poll interval.
	StampFloor(ctx context.Context, conn *pgx.Conn, interval time.Duration)
	// Manages reports whether the upgrader itself keeps c on this host. A
	// step that keeps c runs only where Manages(c) is true; where it is
	// false the platform keeps c and the host logs what does instead.
	Manages(c Concern) bool
	// Instead says in one line what keeps c on this host when the upgrader
	// does not (Manages(c) is false), e.g. "the chart sets the environment".
	Instead(c Concern) string
}

// Concern is a part of an installation that a server's upgrader keeps
// itself and a platform may keep instead.
type Concern int

const (
	// ConcernConfig is the generated configuration: .env.credentials
	// loaded into the environment, secrets moved out of .env.config, and
	// ./sb config generate (.env, Caddyfile), at boot, at the target and on
	// the way back to the source. The database role passwords are made
	// equal to .env before the first connection. On Kubernetes the chart sets the
	// environment.
	ConcernConfig Concern = iota
	// ConcernProgram is the program the upgrader runs: the project
	// directory's git checkout (at the target on a recovery boot, the
	// pre-upgrade branch, restoreGitState on a rollback) and the sb binary
	// (sb.old restored on a rollback). On Kubernetes the program is the
	// upgrader image; the handover commit moves it.
	ConcernProgram
)

// serverHost is the Host of a server: systemd and the unit file.
type serverHost struct{ d *Service }

var _ Host = serverHost{}

func (h serverHost) TakeNotify()             { takeNotifySocket() }
func (h serverHost) Notify(state string)     { sdNotify(state) }
func (h serverHost) AnnounceFloor()          { h.d.announceUnitFloor() }
func (h serverHost) AnnounceFloorIfChanged() { h.d.announceUnitFloorIfChanged() }
func (h serverHost) StampFloor(ctx context.Context, conn *pgx.Conn, interval time.Duration) {
	StampUnitFloor(ctx, conn, h.d.projDir, interval)
}

// Manages: a server's upgrader keeps every concern itself.
func (h serverHost) Manages(Concern) bool { return true }

// Instead: nothing, as a server keeps every concern.
func (h serverHost) Instead(Concern) string { return "" }

// keeps reports whether the upgrader runs step for c on this host; where it
// does not, it logs one line naming the step and what keeps c instead, so a
// step the platform covers is never skipped silently.
func (d *Service) keeps(c Concern, step string) bool {
	h := d.host()
	if h.Manages(c) {
		return true
	}
	fmt.Printf("%s: not run here, %s\n", step, h.Instead(c))
	return false
}

// host returns the Host the service runs on. A Service with no host set
// (NewService and test literals) runs on a server.
func (d *Service) host() Host {
	if d.hst != nil {
		return d.hst
	}
	return serverHost{d: d}
}

// UseHost makes the service run on h (the Kubernetes host); a server keeps
// the default.
func (d *Service) UseHost(h Host) { d.hst = h }

// The configuration steps below run where the host keeps ConcernConfig and
// succeed with nothing done elsewhere; each call site keeps its own error
// handling, so a server runs exactly the commands and messages it ran before.

func (d *Service) loadOperatorCredentials() error {
	if !d.keeps(ConcernConfig, "Load .env.credentials") {
		return nil
	}
	return loadOperatorCredentials(d.projDir)
}

func (d *Service) migrateSecrets(projDir string) ([]string, error) {
	if !d.keeps(ConcernConfig, "Move secrets to .env.credentials") {
		return nil, nil
	}
	return config.MigrateSecrets(projDir)
}

// configGenerateOutput is ./sb config generate with its output returned.
func (d *Service) configGenerateOutput() (string, error) {
	if !d.keeps(ConcernConfig, "./sb config generate") {
		return "", nil
	}
	return runCommandOutput(d.projDir, "./sb", "config", "generate")
}

// configGenerateToLog is `<sb> config generate` with its output in the
// progress log under source; sb is "./sb" (this version) or "./sb.old" (the
// source version's binary, kept for a rollback).
func (d *Service) configGenerateToLog(projDir string, logWriter io.Writer, source string, onAdvance func(), sb string) error {
	if !d.keeps(ConcernConfig, sb+" config generate ("+source+")") {
		return nil
	}
	if sb == "./sb.old" {
		return runCommandToLog(projDir, 2*time.Minute, logWriter, source, onAdvance, "./sb.old", "config", "generate")
	}
	return runCommandToLog(projDir, 2*time.Minute, logWriter, source, onAdvance, "./sb", "config", "generate")
}

// The program steps below run where the host keeps ConcernProgram.

// checkoutTarget moves the project directory's checkout to the upgrade
// target on a recovery boot.
func (d *Service) checkoutTarget(commitSHA string) (string, error) {
	if !d.keeps(ConcernProgram, "git checkout of the target") {
		return "", nil
	}
	return runCommandOutput(d.projDir, "git", "-c", "advice.detachedHead=false", "checkout", commitSHA)
}

// pinPreUpgrade pins the source revision as branch pre-upgrade, the
// fallback restoreGitState returns to.
//
// It runs on every host: in the upgrader pod the branch lives in the StatBus
// clone on the data volume, where the target's pod finds it on a rollback.
func (d *Service) pinPreUpgrade(projDir string) (string, error) {
	return runCommandOutput(projDir, "git", "branch", "-f", "pre-upgrade", "HEAD")
}

// dropPreUpgrade deletes branch pre-upgrade after a completed upgrade.
func (d *Service) dropPreUpgrade() {
	_ = runCommand(d.projDir, "git", "branch", "-D", "pre-upgrade")
}

// SourceReturner is a Host that keeps the program itself (Manages
// ConcernProgram is false) and returns the site to the source version on a
// rollback where a server checks out the source tree (restoreGitState):
// after the snapshot restore, before anything starts the source services.
// The Kubernetes host commits the source's version and chart; the source's
// upgrader then takes over and resumes the rollback.
type SourceReturner interface {
	ReturnToSource(ctx context.Context, sourceSHA string) error
}

// returnToSource is restoreGitState where the host keeps the program: the
// source commit is the pre-upgrade branch (or previousVersion) in the
// project directory's git, as on a server.
func (d *Service) returnToSource(previousVersion string, progress *ProgressLog) error {
	r, ok := d.host().(SourceReturner)
	if !ok {
		d.keeps(ConcernProgram, "Restore the git checkout")
		return nil
	}
	resolved, sha, err := resolveGitRestoreTarget(d.projDir, previousVersion)
	if err != nil {
		return fmt.Errorf("find the source version: %w", err)
	}
	progress.Write("Returning the site to the source version %s (%s) ...", ShortForDisplay(sha), resolved)
	// The source's upgrader replaces this process once the source is
	// committed and continues the rollback (Step rollback stays). That
	// replacement is the handover, not a death: clear the death history so
	// it does not read as the second consecutive rollback death
	// (rollbackResumeIsTerminal) after a rollback that was itself resumed.
	// Handing over with the history uncleared ends at RESTORE-BROKE with the
	// site closed, so a failed clear is returned before the source is
	// committed: the rollback records it as its own degraded terminal (the
	// source-restore boundary in rollbackCompletionErrors), naming the cause.
	// Without a held marker there is no history for a successor to read.
	if d.flagLock != nil {
		if err := d.mutateHeldFlag(func(f *UpgradeFlag) { f.PriorDeathStep = "" }); err != nil {
			return fmt.Errorf("clear the rollback death history before handing over to the source's upgrader: %w", err)
		}
	}
	return r.ReturnToSource(context.Background(), sha)
}

// Keeps is keeps for callers outside the package (the install ladder's
// crash recovery): whether this host's upgrader runs step for c, logging
// what keeps it instead when it does not.
func (d *Service) Keeps(c Concern, step string) bool {
	return d.keeps(c, step)
}
