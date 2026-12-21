package upgrade

import (
	"context"
	"errors"
	"io"
	"net/http"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/dbroles"
	"github.com/statisticsnorway/statbus/cli/internal/monitor"
)

// Runtime is the one interface through which sb upgrade service drives the
// platform it runs on: a server (Docker Compose, systemd) or Kubernetes.
// The approved cut (doc/design/one-upgrader-inventory.md, owner 2026-12-02)
// is Apply, Observe, Logs, KilledForMemory, SetMaintenance and DataPaths;
// the host-pod model (doc/design/k8s-host-pod.md) replaced Handover with
// ProcureSb, as the pod hands over like a server. Step 2 of ticket c1b7dx routes the server calls through it one
// group per commit, so the interface grows with each group; methods not yet
// routed are not declared yet.
type Runtime interface {
	// SetMaintenance turns the maintenance page on (with the note shown to
	// visitors) or off. Removing an absent flag is success.
	SetMaintenance(on bool, note string) error

	// Observe reports the installation's services as the platform sees
	// them: the running ones, or every one with q.Stopped; with q.HealthOf
	// only that service's health. A failure is an *observeError naming the
	// stage that failed, so callers keep their own error texts.
	Observe(ctx context.Context, q ObserveQuery) ([]ServiceState, error)

	// Apply brings the installation to the desired state and returns when
	// it is reached or has failed. A failure is an *applyError naming the
	// stage that failed, with the underlying error's text unchanged.
	Apply(ctx context.Context, desired Desired) error

	// ProcureSb writes ./sb of the commit-tagged statbus-sb image (tag
	// short, the commit's commit_short; commitSHA may be empty) to sbPath:
	// on a server with docker (sbimage.ProcureShort), in the upgrader pod
	// from the registry, which has no container engine. The binary swap and
	// the handover around it are the upgrader's own, the same on both.
	ProcureSb(short, commitSHA, sbPath string) error

	// ReleaseFromRegistry reports where a tagged release's ./sb and its
	// "built" state come from. false (a server): the GitHub Release's
	// release-manifest.json and its sb asset. true (Kubernetes): a release
	// is its commit, as at first start and for commit upgrades, so ./sb is
	// statbus-sb:<commit_short> from the site's registry (ProcureSb) and
	// built means its images are there (ImagesPublished). One Kubernetes
	// path whether or not the site mirrors the repository, and no GitHub
	// Release is needed, so a site whose Git and registry are its own
	// mirrors reaches nothing on github.com (task cdmzy6). The target
	// commit's trusted signature is its identity on both.
	ReleaseFromRegistry() bool

	// Volumes are the platform's own volumes the health reading's disk check
	// measures, each by its fill against its own size (monitor.DiskResult):
	// on Kubernetes the upgrader pod's mounts, one per StatBus volume. A
	// server has one disk, measured by the GB policy, and returns none.
	Volumes() []monitor.Volume

	// ServingProbes are the health reading's services, API and site probes
	// measured through the platform (task qm20wj): on Kubernetes the
	// workloads' pod readiness, the rest pod's readiness on its Service and
	// the site as the proxy's Service serves its name. A server returns nil
	// and keeps the docker compose probes (monitor.DefaultProbes).
	ServingProbes() *monitor.ServingProbes

	// DataPaths names where the snapshot copy reads the database (pgdata)
	// and keeps its snapshots. On a server pgdata is the database's Docker
	// volume, mounted into the copy's helper container; on Kubernetes both
	// are paths mounted into the upgrader pod.
	DataPaths() (pgdata, snapshots string)

	// Logs returns the last lines of a service's output. On a failed read it
	// returns whatever output was captured together with the error; a
	// *logsCommandError marks a command that could not be constructed.
	Logs(ctx context.Context, service string, lines int) (string, error)

	// KilledForMemory reports how a service's container last ended, the
	// evidence the migration OOM classifier reads (OOMKilled, exit code,
	// start time). ok=false means no evidence could be read. It carries the
	// evidence rather than a bare bool because the classifier distinguishes
	// an OS memory kill from a plain SIGKILL exit and a restart during the
	// migration (migrate_oom_probe.go).
	KilledForMemory(ctx context.Context, service string) (st ContainerExit, ok bool)
	// ImagesPublished reports whether every image the version tagged tag
	// (its commit_short) runs is published, so a candidate can be offered.
	ImagesPublished(ctx context.Context, tag string) bool

	// StorageRoot is the directory whose filesystem holds the services'
	// data (images and volumes), checked against the disk policy before an
	// upgrade, beside the backup root.
	StorageRoot(ctx context.Context) (string, error)

	// QuiesceClients stops those of the database's clients (worker, app,
	// rest) that run and returns the ones it stopped, before migrations.
	QuiesceClients(ctx context.Context) ([]string, error)

	// DumpsDir is where the scheduled logical backups (pg_dump -Fc) live.
	DumpsDir() string

	// DumpDatabase takes one scheduled logical backup into DumpsDir and
	// returns its path (dbdump: atomic, slot-prefixed name).
	DumpDatabase(ctx context.Context) (string, error)

	// RenderedServingImages is the image reference each serving service
	// (sourceServingServices) is configured to run from the current
	// configuration, whether or not it runs. Its error text names what
	// could not be read; the caller reports it as an unknown source era.
	RenderedServingImages(ctx context.Context) (map[string]string, error)

	// ImageReferenceID is the immutable identity (sha256:<hex>) image
	// reference names now, in the form ServiceState.ImageID records for a
	// running service, so a proof compares what a reference names with what
	// runs. A missing image is an error.
	ImageReferenceID(ctx context.Context, reference string) (string, error)

	// SnapshotData copies the stopped database's data (DataPaths pgdata)
	// into dest, streaming the copy's output to out, and returns rsync's
	// --stats summary. rsyncShell is the server's helper-container script
	// (copy, then hand the files to the deploy user); a runtime that copies
	// in place of a helper container runs the same rsync options.
	SnapshotData(out io.Writer, dest, rsyncShell string) (string, error)

	// RestoreData makes the database's data equal to the snapshot source,
	// leaving out the operator configuration snapshot kept beside it.
	RestoreData(out io.Writer, source string) error

	// InspectServicesCommand is the command an operator runs to see every
	// service, stopped ones included, named in recovery guidance.
	InspectServicesCommand() string

	// InstallCommand is the repair an operator runs after a park or a
	// failed rollback (sb install, run where the upgrader runs), as recovery
	// guidance names it.
	InstallCommand() string

	// PostgRESTHealthURL is the URL of PostgREST's anonymous auth_status
	// RPC as the upgrader reaches it: the functional health probe after a
	// restart.
	PostgRESTHealthURL() (string, error)

	// PostgRESTReadyTarget names where PostgREST's readiness (connection
	// pool and schema cache loaded, admin /ready) is read, for messages; it
	// fails when the runtime cannot locate it.
	PostgRESTReadyTarget() (string, error)

	// ProbePostgRESTReady reads PostgREST's readiness once: 200 when ready,
	// another status when PostgREST answered but is not ready, an error when
	// it could not be reached.
	ProbePostgRESTReady(client *http.Client) (status int, err error)

	// AdminPsql runs psql as the admin on the db container's local socket
	// (dbroles.PsqlCommand), where the admin is trusted whatever the role
	// passwords hold: how the role-password sync reaches the database.
	AdminPsql() dbroles.Runner

	// ServiceSections are the support bundle's view of the services: how
	// the platform lists them and each one's recent output, titled as an
	// operator would ask for them there.
	ServiceSections(ctx context.Context) []BundleSection

	// SettleUpgrader moves the upgrader's own host to the version the
	// checkout now runs, as the last action of a completed upgrade: on
	// Kubernetes the site's values name that version's statbus-upgrader by
	// digest, so a release whose frame changed replaces the upgrader pod
	// once, and one whose frame did not leaves it. A server's host is the
	// machine, and its unit file is the install fixup's: nothing moves.
	SettleUpgrader(ctx context.Context) error
}

// ObserveQuery selects what Observe reads.
type ObserveQuery struct {
	// Stopped includes services that are not running.
	Stopped bool
	// HealthOf, when set, reads only that service's health (ServiceState
	// Healthy) and lists nothing else.
	HealthOf string
}

// ServiceState is one container of the installation as the runtime reports
// it. Image and ImageID are what the runtime lists; RequestedImage and
// DaemonImageID read the container's own identity.
type ServiceState struct {
	ID      string
	Service string
	State   string
	Image   string
	ImageID string
	// Healthy is set by an Observe with HealthOf.
	Healthy bool
	// RequestedImage returns the image reference the container was created
	// from. It runs the runtime's read only when called, so callers keep
	// their order and error texts.
	RequestedImage func(ctx context.Context) (string, error)
	// DaemonImageID returns the immutable ID of the image the container
	// runs. It runs the runtime's read only when called, so callers keep
	// their order and error texts.
	DaemonImageID func(ctx context.Context) (string, error)
}

// Desired is the state Apply brings the installation to: Apply stops Stop,
// then pulls the images when Pull is set, then starts Start.
type Desired struct {
	// Stop lists the services that must not run, stopped in this order.
	Stop []string
	// VerifyStoppedWithin, when positive, makes Apply wait until every Stop
	// service is observed stopped, failing once this budget is spent.
	VerifyStoppedWithin time.Duration
	// Pull fetches the images of the installation's version before starting.
	Pull bool
	// Start lists the services that must run.
	Start []string
	// Recreate starts Start from the installation's current version,
	// replacing containers whose definition changed; false resumes the
	// existing containers as they are.
	Recreate bool
	// Timeout bounds the pull and the start.
	Timeout time.Duration
	// HealthyWithin is how long the caller then waits for the started
	// services to become healthy. Docker's start returns once the containers
	// run and leaves that wait to the caller; Kubernetes's returns only once
	// the pods are ready, so it waits Timeout plus HealthyWithin, the same
	// total.
	HealthyWithin time.Duration
	// Docker holds the server runner details, kept byte-identical in step 2;
	// step 3 collapses what the Git implementation shows unneeded. The Git
	// implementation ignores it.
	Docker dockerApply
}

// dockerRunMode selects which of the server's command runners a compose up
// uses, so each call site keeps the runner, and so the log and error
// output, it had before Apply existed.
type dockerRunMode int

const (
	dockerRunOutput      dockerRunMode = iota // runPreparedCommandOutput: combined output returned
	dockerRunLogCtx                           // runPreparedCommandToLogCtx: streamed to File
	dockerRunLogCapture                       // runPreparedCommandToLogCapture: streamed to File, stderr tail returned
	dockerRunWithTimeout                      // runPreparedCommandWithTimeout: no output kept
	dockerRunUnprepared                       // runCommandOutput (resume only): unbounded by Timeout, errors carry their full text
)

// dockerApply is the server runner detail of a Desired (see Desired.Docker).
type dockerApply struct {
	Mode  dockerRunMode
	File  io.Writer // progress log the runner streams to (log modes)
	Label string    // source label of the streamed lines
	Bump  func()    // called as output advances
	// RunnerName is the command name the runner reports in timeouts and
	// logs; empty means "docker compose up".
	RunnerName string
	// NoBuild and NoDeps add --no-build and --no-deps to compose up.
	NoBuild bool
	NoDeps  bool
	// CommitShort, when set, pulls quietly for that commit's image tag with
	// output passed through to the process's stdout and stderr.
	CommitShort string
	// StartProxyContainer resumes the existing proxy container by ID
	// (docker start), without starting its compose dependencies.
	StartProxyContainer bool
}

// applyStage names where an Apply call failed.
type applyStage int

const (
	applyStageStop   applyStage = iota // stopping the services failed
	applyStageVerify                   // the services were not observed stopped in time
	applyStagePull                     // pulling the images failed
	applyStageStart                    // starting the services failed
)

// applyError is an Apply failure. Its text is the underlying error's.
// output is what the failed command printed (the stderr tail or combined
// output, by runner); notBuilt marks a command that could not be constructed.
type applyError struct {
	stage    applyStage
	err      error
	output   string
	notBuilt bool
}

func (e *applyError) Error() string { return e.err.Error() }
func (e *applyError) Unwrap() error { return e.err }

// applyErrorOutput is the failed command's output of an *applyError, or "".
func applyErrorOutput(err error) string {
	var ae *applyError
	if errors.As(err, &ae) {
		return ae.output
	}
	return ""
}

// applyNotBuilt reports whether err is an *applyError whose command could
// not be constructed.
func applyNotBuilt(err error) bool {
	var ae *applyError
	return errors.As(err, &ae) && ae.notBuilt
}

// applyWithProgress applies desired with the server runner the progress
// log selects: streamed to the log under label with the stderr tail kept
// when there is a log, combined output otherwise. runnerName is what the
// runner reports. It returns the command's output with Apply's error.
func (d *Service) applyWithProgress(ctx context.Context, desired Desired, progress *ProgressLog, label, runnerName string) (string, error) {
	desired.Docker.RunnerName = runnerName
	if progress != nil {
		desired.Docker.Mode = dockerRunLogCapture
		desired.Docker.File = progress.File()
		desired.Docker.Label = label
		desired.Docker.Bump = progress.bump
	} else {
		desired.Docker.Mode = dockerRunOutput
	}
	err := d.runtime().Apply(ctx, desired)
	return applyErrorOutput(err), err
}

// unwrapApplyError returns the underlying error of an *applyError, so a
// caller that used to hold the stop or verify error directly keeps holding
// exactly that value; any other error is returned as it is.
func unwrapApplyError(err error) error {
	var ae *applyError
	if errors.As(err, &ae) {
		return ae.err
	}
	return err
}

// observeStage names where an Observe call failed.
type observeStage int

const (
	observeStageBuild observeStage = iota // the command could not be constructed
	observeStageRun                       // the command ran and failed
	observeStageParse                     // the output could not be parsed
)

// observeError is an Observe failure. err is the underlying error and stderr
// the command's stderr for observeStageRun.
type observeError struct {
	stage  observeStage
	err    error
	stderr string
}

func (e *observeError) Error() string {
	if e.stage == observeStageRun {
		return "docker compose ps -a: " + e.err.Error() + " (stderr: " + e.stderr + ")"
	}
	return e.err.Error()
}
func (e *observeError) Unwrap() error { return e.err }

// dockerRuntime is the server Runtime: Docker Compose and host files under
// the service's project directory and $HOME.
type dockerRuntime struct {
	projDir    string
	removePath func(path string) error
	// upgrader is the service whose binary procurement, systemd mode and
	// inherited upgrade lock the server's exit-42 handoff uses.
	upgrader *Service
}

// logsCommandError is a Logs failure to construct the command at all, as
// distinct from a command that ran and failed. Its text is the underlying
// error's, unchanged.
type logsCommandError struct{ err error }

func (e *logsCommandError) Error() string { return e.err.Error() }
func (e *logsCommandError) Unwrap() error { return e.err }

// docker returns the server runtime for the Docker-only reads that have no
// place in Runtime yet (listed under "Open for step 3" in
// doc/design/one-upgrader-inventory.md).
func (d *Service) docker() dockerRuntime {
	return dockerRuntime{projDir: d.projDir, removePath: d.removePath, upgrader: d}
}

// runtime returns the Runtime the service drives. A Service with no runtime
// set (NewService and test literals) uses the server runtime.
func (d *Service) runtime() Runtime {
	if d.rt != nil {
		return d.rt
	}
	return d.docker()
}

// Constructors for the staged failures, so a Runtime outside this package
// (the Git implementation in cli/internal/k8s) reports them the same way.

// Stages of a failed Observe or Apply, for the constructors below.
const (
	ObserveStageRun   = observeStageRun
	ObserveStageParse = observeStageParse
	ApplyStageStop    = applyStageStop
	ApplyStageVerify  = applyStageVerify
	ApplyStagePull    = applyStagePull
	ApplyStageStart   = applyStageStart
)

// ObserveFailed is an Observe failure at stage; detail is what the platform
// printed.
func ObserveFailed(stage observeStage, err error, detail string) error {
	return &observeError{stage: stage, err: err, stderr: detail}
}

// ApplyFailed is an Apply failure at stage; output is what the platform
// printed.
func ApplyFailed(stage applyStage, err error, output string) error {
	return &applyError{stage: stage, err: err, output: output}
}

// UseRuntime makes the service drive rt instead of the server runtime: the
// upgrader pod passes the Git implementation.
func (d *Service) UseRuntime(rt Runtime) { d.rt = rt }

// FailureStage names the stage of an Apply failure ("stop", "verify",
// "pull", "start") or an Observe failure ("build", "run", "parse"), and ""
// for any other error. The runtime contract suite (runtimecontract) reads
// it to hold both runtimes to the same stage.
func FailureStage(err error) string {
	var ae *applyError
	if errors.As(err, &ae) {
		return [...]string{"stop", "verify", "pull", "start"}[ae.stage]
	}
	var oe *observeError
	if errors.As(err, &oe) {
		return [...]string{"build", "run", "parse"}[oe.stage]
	}
	return ""
}
