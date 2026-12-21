// Package runtimecontract is the one table of what upgrade.Runtime means,
// run through both implementations: the server's dockerRuntime
// (cli/internal/upgrade, runtime_contract_test.go, docker argv recorded by a
// PATH shim) and the Kubernetes GitRuntime (cli/internal/k8s,
// runtime_contract_test.go, against a fake Kubernetes API server).
//
// The server's runtime defines the meaning and Kubernetes mirrors it (task
// af1ykw). Each case states the meaning once, in neutral terms, so the same
// expectation is checked on both sides; DockerArgv pins the exact commands
// the server runs today, the "same argv" evidence for collapsing
// Desired.Docker (task 3zj8jk). Where the two differ on purpose, or where the
// difference is known and owned by a ticket, Differs names it and the
// per-runtime fields (WantDocker, WantGit) say what each does.
//
// The package holds data only and imports nothing of upgrade, so both
// packages' tests import it without a cycle; only tests import it.
package runtimecontract

import "time"

// Services are the installation's services in the order both runtimes list
// them (k8s.Services).
var Services = []string{"db", "rest", "app", "worker", "proxy"}

// Call is the one Runtime method a case exercises; exactly one field is set.
type Call struct {
	Apply       *Apply
	Observe     *Observe
	Logs        *Logs
	Killed      string // KilledForMemory(service)
	Snapshot    bool   // SnapshotData(out, {dest}, RsyncShell)
	Restore     bool   // RestoreData(out, {source})
	Maintenance *Maintenance
}

// Apply mirrors upgrade.Desired field for field. Docker mirrors
// Desired.Docker: the server runner detail Kubernetes ignores.
type Apply struct {
	Stop                []string
	VerifyStoppedWithin time.Duration
	Pull                bool
	Start               []string
	Recreate            bool
	Timeout             time.Duration
	HealthyWithin       time.Duration
	Docker              DockerDetail
}

// DockerDetail mirrors upgrade.dockerApply. Mode names the runner:
// "" (combined output), "output-file" (combined output with the progress
// log as File), "log-ctx", "log-capture", "with-timeout" or "unprepared".
type DockerDetail struct {
	Mode                string
	NoBuild, NoDeps     bool
	CommitShort         string
	StartProxyContainer bool
}

// Observe mirrors upgrade.ObserveQuery.
type Observe struct {
	Stopped  bool
	HealthOf string
}

// Logs is Logs(service, lines).
type Logs struct {
	Service string
	Lines   int
}

// Maintenance is SetMaintenance(On, Note).
type Maintenance struct {
	On   bool
	Note string
}

// World is the platform before the call.
type World struct {
	// Stopped services are not running; every other service runs.
	Stopped []string
	// Unhealthy services run but are not healthy.
	Unhealthy []string
	// MissingImages makes the version's images unpublished: a pull fails.
	MissingImages bool
	// OOMKilled: the service's container last ended killed for memory,
	// exit 137, and runs again.
	OOMKilled bool
	// MaintenanceOn: the maintenance marker exists before the call.
	MaintenanceOn bool
}

// Outcome is the meaning both runtimes must reach.
type Outcome struct {
	// Stage of the failure ("stop", "verify", "pull", "start"; Observe:
	// "run"), "" for success.
	Stage string
	// Running is the set of running services after an Apply.
	Running []string
	// Observed is "service state" per listed ServiceState, in order.
	Observed []string
	// Healthy is the HealthOf answer.
	Healthy bool
	// Output is Logs' returned text, or a line SnapshotData's summary holds.
	Output string
	// Exit is KilledForMemory's evidence: ok, OOMKilled, ExitCode, Running.
	Exit *Exit
	// Marker is the maintenance marker's content after the call; "" means
	// absent.
	Marker string
}

// Exit is the evidence KilledForMemory reports.
type Exit struct {
	OK, OOMKilled, Running bool
	ExitCode               int
}

// Case is one row of the contract.
type Case struct {
	// Step is the upgrade step (1-8) an Apply case serves and Site the call
	// site whose Desired it passes; 0 and "" for the other methods.
	Step int
	Site string
	// SiteProof says how Site is tied to the Desired the case passes:
	// "driven" (TestRuntimeContractSites calls the Service method that holds
	// Site over the docker shim and gets this case's DockerArgv), the name of
	// an existing upgrade test that records the site's docker argv, or "read"
	// (the site sits inside executeUpgrade, applyNewSbUpgrading, rollback,
	// ReattemptRestore or completeInProgressUpgrade, which no test drives to
	// it with argv recorded; the Desired was copied by reading the code).
	SiteProof string
	Name      string
	Meaning   string
	World     World
	Call      Call
	Want      Outcome
	// WantDocker and WantGit replace Want on that side, only where Differs
	// names why (TestCasesNameTheirDifferences).
	WantDocker, WantGit *Outcome
	Differs             string
	// DockerArgv is every docker command the server runs, in order, after
	// "docker". Placeholders: {volume} the db volume, {dest} and {source}
	// the snapshot directories, {rsync} the case's RsyncShell.
	DockerArgv [][]string
	// GitArgv is every external command the pod runs (rsync), with {pgdata}
	// the pod's data directory and {uid}/{gid} its user; API requests are
	// not pinned.
	GitArgv [][]string
}

// RsyncShell is the server's snapshot helper script the cases pass.
const RsyncShell = "rsync -a --stats /source/ /backup/"

// SnapshotSummary is a line of rsync's --stats summary both copies return.
const SnapshotSummary = "Number of files: 3"

// LogsText is what the platform prints for a 50-line tail.
const LogsText = "last 50 lines\n"

var (
	all        = Services
	clients    = []string{"app", "worker", "rest"}
	serving    = []string{"app", "worker", "rest", "proxy"}
	preRestore = []string{"app", "worker", "rest", "db"}
	psAll      = []string{"compose", "ps", "-a", "--format", "json"}
)

func observed(state string, services ...string) []string {
	out := make([]string, len(services))
	for i, s := range services {
		out[i] = s + " " + state
	}
	return out
}

// Cases is the contract.
var Cases = []Case{
	// The upgrade steps Apply serves, keyed by step and call site (owl's
	// reading at 2259b731f, confirmed), each with the Desired its site
	// passes today. Sites within a step differ in argv; they are recorded,
	// not unified.
	{
		Step: 1, Site: "service.go:9046", SiteProof: "TestExecuteUpgradePreBackupStopsClientsThenDatabase", Name: "stop the clients before the backup",
		Meaning:    "The clients stop; the database and proxy keep running.",
		Call:       Call{Apply: &Apply{Stop: []string{"app", "worker", "rest"}}},
		Want:       Outcome{Running: []string{"db", "proxy"}},
		DockerArgv: [][]string{{"compose", "stop", "app", "worker", "rest"}},
		Differs:    "Kubernetes always waits until the stopped services have no pod (within Timeout); the server waits only with VerifyStoppedWithin.",
	},
	{
		Step: 1, Site: "service.go:14110", SiteProof: "driven", Name: "contain the clients before recovery",
		Meaning:    "The clients stop and are observed stopped within the pre-restore budget.",
		Call:       Call{Apply: &Apply{Stop: clients, VerifyStoppedWithin: 30 * time.Second}},
		Want:       Outcome{Running: []string{"db", "proxy"}},
		DockerArgv: [][]string{{"compose", "stop", "app", "worker", "rest"}, psAll},
	},
	{
		Step: 2, Site: "service.go:9056", SiteProof: "TestExecuteUpgradePreBackupStopsClientsThenDatabase", Name: "stop the database before the backup",
		Meaning:    "The database stops after its clients.",
		World:      World{Stopped: clients},
		Call:       Call{Apply: &Apply{Stop: []string{"db"}}},
		Want:       Outcome{Running: []string{"proxy"}},
		DockerArgv: [][]string{{"compose", "stop", "db"}},
		Differs:    "As step 1: Kubernetes always waits for no pod.",
	},
	{
		Step: 3, Site: "service.go:14500", SiteProof: "TestRestoreReattemptSecondActorCannotRestoreAgain", Name: "stop everything and verify before a restore",
		Meaning:    "Clients and database stop and are observed stopped; the proxy keeps serving the maintenance page.",
		Call:       Call{Apply: &Apply{Stop: preRestore, VerifyStoppedWithin: 30 * time.Second}},
		Want:       Outcome{Running: []string{"proxy"}},
		DockerArgv: [][]string{{"compose", "stop", "app", "worker", "rest", "db"}, psAll},
	},
	{
		Step: 3, Site: "service.go:14623", SiteProof: "TestRollbackStopsEverythingAndVerifiesBeforeRestore", Name: "stop everything and verify before a restore (recovery)",
		Meaning:    "As service.go:14500.",
		Call:       Call{Apply: &Apply{Stop: preRestore, VerifyStoppedWithin: 30 * time.Second}},
		Want:       Outcome{Running: []string{"proxy"}},
		DockerArgv: [][]string{{"compose", "stop", "app", "worker", "rest", "db"}, psAll},
	},
	{
		Step: 4, Site: "service.go:11207", SiteProof: "TestApplyNewSbUpgradingPullsThenStartsDatabase", Name: "fetch the version's images",
		Meaning:    "The checkout's version's images are available before anything starts; nothing else changes.",
		Call:       Call{Apply: &Apply{Pull: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "output-file"}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "--profile", "all", "pull"}},
		Differs:    "Kubernetes pulls nothing (the nodes pull): Pull checks each image is published in the site's registry.",
	},
	{
		Step: 4, Site: "service.go:11207", SiteProof: "TestApplyNewSbUpgradingUnpublishedImagesFailAtPull", Name: "fetch an unpublished version's images",
		Meaning:    "A version whose images cannot be had fails at stage pull.",
		World:      World{MissingImages: true},
		Call:       Call{Apply: &Apply{Pull: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "output-file"}}},
		Want:       Outcome{Stage: "pull", Running: all},
		DockerArgv: [][]string{{"compose", "--profile", "all", "pull"}},
	},
	{
		Step: 4, Site: "exec.go:415", SiteProof: "driven", Name: "fetch a commit's images",
		Meaning:    "As service.go:11207, for the commit Docker.CommitShort names (quiet, output passed through).",
		Call:       Call{Apply: &Apply{Pull: true, Timeout: 10 * time.Minute, Docker: DockerDetail{CommitShort: "abcd1234"}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "--profile", "all", "pull", "--quiet"}},
		Differs:    "Kubernetes checks the checkout's version, not CommitShort: 3zj8jk must carry the commit in Desired if they can differ.",
	},
	{
		Step: 5, Site: "service.go:11231", SiteProof: "TestApplyNewSbUpgradingPullsThenStartsDatabase", Name: "start the database at the checkout's version",
		Meaning:    "The database runs at the checkout's version.",
		World:      World{Stopped: preRestore},
		Call:       Call{Apply: &Apply{Start: []string{"db"}, Recreate: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "log-ctx", NoBuild: true}}},
		Want:       Outcome{Running: []string{"db", "proxy"}},
		DockerArgv: [][]string{{"compose", "up", "-d", "--no-build", "db"}},
	},
	{
		Step: 5, Site: "service.go:10935", SiteProof: "driven", Name: "start the source database",
		Meaning:    "As service.go:11231, without its dependencies.",
		World:      World{Stopped: preRestore},
		Call:       Call{Apply: &Apply{Start: []string{"db"}, Recreate: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "log-capture", NoBuild: true, NoDeps: true}}},
		Want:       Outcome{Running: []string{"db", "proxy"}},
		DockerArgv: [][]string{{"compose", "up", "-d", "--no-build", "--no-deps", "db"}},
	},
	{
		Step: 5, Site: "exec.go:1416", SiteProof: "driven", Name: "ensure the database is up",
		Meaning:    "As service.go:11231; compose may build.",
		World:      World{Stopped: preRestore},
		Call:       Call{Apply: &Apply{Start: []string{"db"}, Recreate: true, Timeout: 2 * time.Minute, HealthyWithin: 60 * time.Second}},
		Want:       Outcome{Running: []string{"db", "proxy"}},
		DockerArgv: [][]string{{"compose", "up", "-d", "db"}},
	},
	{
		Step: 6, Site: "service.go:5255", SiteProof: "TestInlineInterruptedReconciliation", Name: "start the serving tier (appended upgrade)",
		Meaning:    "The serving tier runs at the checkout's version.",
		World:      World{Stopped: serving},
		Call:       Call{Apply: &Apply{Start: serving, Recreate: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "log-capture", NoBuild: true}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "up", "-d", "--no-build", "app", "worker", "rest", "proxy"}},
	},
	{
		Step: 6, Site: "service.go:10000", SiteProof: "TestParkedSuccessorConvergenceFailureIsNamedTerminalNoRetry", Name: "start the serving tier (park successor)",
		Meaning:    "As service.go:5255, without dependencies.",
		World:      World{Stopped: serving},
		Call:       Call{Apply: &Apply{Start: serving, Recreate: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "log-capture", NoBuild: true, NoDeps: true}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "up", "-d", "--no-build", "--no-deps", "app", "worker", "rest", "proxy"}},
	},
	{
		Step: 6, Site: "service.go:10810", SiteProof: "TestStartSourceApplicationStackLegacyPreCaptureRecreatesWhenContainersAreAbsent", Name: "start the source serving tier (recreated)",
		Meaning:    "As service.go:10000.",
		World:      World{Stopped: serving},
		Call:       Call{Apply: &Apply{Start: serving, Recreate: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "log-capture", NoBuild: true, NoDeps: true}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "up", "-d", "--no-build", "--no-deps", "app", "worker", "rest", "proxy"}},
	},
	{
		Step: 6, Site: "service.go:11527", SiteProof: "TestApplyNewSbUpgradingStartsServingTierAfterMigrations", Name: "start the serving tier (upgrade step 11)",
		Meaning:    "As service.go:5255.",
		World:      World{Stopped: serving},
		Call:       Call{Apply: &Apply{Start: serving, Recreate: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "log-capture", NoBuild: true}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "up", "-d", "--no-build", "app", "worker", "rest", "proxy"}},
	},
	{
		Step: 6, Site: "service.go:13193", SiteProof: "driven", Name: "restart the clients after a failed client stop",
		Meaning:    "abortFailedPreBackupStop from 9049: the clients run again at the checkout's version; compose may build.",
		World:      World{Stopped: clients},
		Call:       Call{Apply: &Apply{Start: []string{"app", "worker", "rest"}, Recreate: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "with-timeout"}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "up", "-d", "app", "worker", "rest"}},
	},
	{
		Step: 6, Site: "service.go:13193", SiteProof: "driven", Name: "restart the clients and database after a failed database stop",
		Meaning:    "abortFailedPreBackupStop from 9059: clients and database run again; the proxy is not named.",
		World:      World{Stopped: preRestore},
		Call:       Call{Apply: &Apply{Start: preRestore, Recreate: true, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "with-timeout"}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "up", "-d", "app", "worker", "rest", "db"}},
	},
	{
		Step: 6, Site: "exec.go:2548", SiteProof: "driven", Name: "restart the serving tier",
		Meaning:    "As service.go:5255; compose may build.",
		World:      World{Stopped: serving},
		Call:       Call{Apply: &Apply{Start: serving, Recreate: true, Timeout: 5 * time.Minute}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "up", "-d", "app", "worker", "rest", "proxy"}},
	},
	{
		Step: 7, Site: "service.go:9793", SiteProof: "driven", Name: "resume the serving tier (park target)",
		Meaning:    "The existing serving containers run again as they are.",
		World:      World{Stopped: serving},
		Call:       Call{Apply: &Apply{Start: serving, Timeout: 2 * time.Minute, Docker: DockerDetail{Mode: "log-capture"}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "start", "app", "worker", "rest", "proxy"}},
	},
	{
		Step: 7, Site: "service.go:9886", SiteProof: "driven", Name: "resume the serving tier (park source)",
		Meaning:    "As service.go:9793.",
		World:      World{Stopped: serving},
		Call:       Call{Apply: &Apply{Start: serving, Timeout: 2 * time.Minute, Docker: DockerDetail{Mode: "log-capture"}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "start", "app", "worker", "rest", "proxy"}},
	},
	{
		Step: 7, Site: "service.go:10810", SiteProof: "TestStartSourceApplicationStackStartsOnlyVerifiedSourceEraContainers", Name: "resume the source serving tier (not recreated)",
		Meaning:    "As service.go:9793.",
		World:      World{Stopped: serving},
		Call:       Call{Apply: &Apply{Start: serving, Timeout: 5 * time.Minute, Docker: DockerDetail{Mode: "log-capture"}}},
		Want:       Outcome{Running: all},
		DockerArgv: [][]string{{"compose", "start", "app", "worker", "rest", "proxy"}},
	},
	{
		Step: 8, Site: "exec.go:1522", SiteProof: "driven", Name: "resume the existing database and its route",
		Meaning:    "startDatabaseAndItsProxy: the database and the existing proxy run again, the clients stay stopped.",
		World:      World{Stopped: all},
		Call:       Call{Apply: &Apply{Start: []string{"db"}, Docker: DockerDetail{Mode: "unprepared", StartProxyContainer: true}}},
		Want:       Outcome{Running: []string{"db", "proxy"}},
		WantGit:    &Outcome{Running: []string{"db"}},
		DockerArgv: [][]string{{"compose", "start", "db"}, {"compose", "ps", "-a", "-q", "proxy"}, {"start", "proxy-id"}},
		Differs:    "Docker.StartProxyContainer is the only place the proxy is named: Kubernetes ignores Desired.Docker and starts db alone. 3zj8jk: the step must name the proxy.",
	},
	{
		Name:       "observe running",
		Meaning:    "Observe lists the running services.",
		World:      World{Stopped: []string{"worker"}},
		Call:       Call{Observe: &Observe{}},
		Want:       Outcome{Observed: observed("running", "db", "rest", "app", "proxy")},
		DockerArgv: [][]string{{"compose", "ps", "--format", "json"}},
	},
	{
		Name:       "observe stopped too",
		Meaning:    "Observe with Stopped lists every service, a stopped one as exited.",
		World:      World{Stopped: []string{"worker"}},
		Call:       Call{Observe: &Observe{Stopped: true}},
		Want:       Outcome{Observed: []string{"db running", "rest running", "app running", "worker exited", "proxy running"}},
		DockerArgv: [][]string{psAll},
	},
	{
		Name:       "observe health",
		Meaning:    "HealthOf reads only that service's health.",
		Call:       Call{Observe: &Observe{HealthOf: "db"}},
		Want:       Outcome{Observed: []string{"db "}, Healthy: true},
		WantGit:    &Outcome{Observed: []string{"db running"}, Healthy: true},
		DockerArgv: [][]string{{"compose", "exec", "db", "pg_isready", "-U", "postgres"}},
		Differs:    "The server's health read names only the service (no State); Kubernetes reports the pod's state with it.",
	},
	{
		Name:       "observe health of an unhealthy service",
		Meaning:    "An unhealthy service is reported not healthy, as a run failure.",
		World:      World{Unhealthy: []string{"db"}},
		Call:       Call{Observe: &Observe{HealthOf: "db"}},
		Want:       Outcome{Stage: "run", Observed: []string{"db "}},
		WantGit:    &Outcome{Stage: "run", Observed: []string{"db running"}},
		DockerArgv: [][]string{{"compose", "exec", "db", "pg_isready", "-U", "postgres"}},
		Differs:    "As observe health: Kubernetes reports the pod's state.",
	},
	{
		Name:       "logs",
		Meaning:    "Logs returns the service's last lines.",
		Call:       Call{Logs: &Logs{Service: "db", Lines: 50}},
		Want:       Outcome{Output: LogsText},
		DockerArgv: [][]string{{"compose", "logs", "--tail", "50", "--no-color", "db"}},
	},
	{
		Name:       "logs of a stopped service",
		Meaning:    "A stopped service's last output.",
		World:      World{Stopped: []string{"db"}},
		Call:       Call{Logs: &Logs{Service: "db", Lines: 50}},
		Want:       Outcome{Output: LogsText},
		WantGit:    &Outcome{Stage: "error"},
		DockerArgv: [][]string{{"compose", "logs", "--tail", "50", "--no-color", "db"}},
		Differs:    "A stopped container keeps its output; a workload scaled to zero has no pod, so Kubernetes fails.",
	},
	{
		Name:    "killed for memory",
		Meaning: "KilledForMemory reports the container's last end: killed for memory, exit 137.",
		World:   World{OOMKilled: true},
		Call:    Call{Killed: "db"},
		Want:    Outcome{Exit: &Exit{OK: true, OOMKilled: true, ExitCode: 137, Running: true}},
		DockerArgv: [][]string{
			{"compose", "ps", "--all", "--quiet", "db"},
			{"inspect", "--format", "{{json .State}}", "db-id"},
		},
		Differs: "StartedAt: the server reports the container's current start; Kubernetes reports the killed run's start (lastState.terminated), so the classifier's \"restarted during the migration\" note never fires there. Reported to snail; not pinned here.",
	},
	{
		Name:       "snapshot",
		Meaning:    "SnapshotData copies the stopped database's data into dest and returns rsync's --stats summary.",
		Call:       Call{Snapshot: true},
		Want:       Outcome{Output: SnapshotSummary},
		DockerArgv: [][]string{{"run", "--rm", "-v", "{volume}:/source:ro", "-v", "{dest}:/backup", "alpine", "sh", "-c", "{rsync}"}},
		GitArgv:    [][]string{{"-a", "--super", "--chown={uid}:{gid}", "--chmod=u=rwX,go=rX", "--delete", "--stats", "{pgdata}/", "{dest}/"}},
		Differs:    "The server copies in an alpine helper container running RsyncShell; the pod runs rsync itself with the same options.",
	},
	{
		Name:    "restore",
		Meaning: "RestoreData makes the database's data equal to source, leaving out the operator configuration snapshot.",
		Call:    Call{Restore: true},
		DockerArgv: [][]string{{"run", "--rm", "-v", "{source}:/source:ro", "-v", "{volume}:/dest", "alpine", "sh", "-c",
			"apk add --no-cache rsync >/dev/null 2>&1 && rsync -a --delete --exclude=/.statbus-operator-config-snapshot/ /source/ /dest/"}},
		GitArgv: [][]string{{"-a", "--super", "--numeric-ids", "--delete", "--exclude=/.statbus-operator-config-snapshot/", "{source}/", "{pgdata}/"}},
		Differs: "Helper container on the server, rsync in the pod; the pod adds --super --numeric-ids to keep owners by number as root does.",
	},
	{
		Name:    "maintenance on",
		Meaning: "SetMaintenance on writes the marker with the note.",
		Call:    Call{Maintenance: &Maintenance{On: true, Note: "upgrading\n"}},
		Want:    Outcome{Marker: "upgrading\n"},
	},
	{
		Name:    "maintenance on without a note",
		Meaning: "An empty note.",
		Call:    Call{Maintenance: &Maintenance{On: true}},
		Want:    Outcome{Stage: "error"},
		WantGit: &Outcome{Marker: "upgrade in progress\n"},
		Differs: "The server refuses an empty note; Kubernetes writes a default one. No caller passes an empty note today. Reported to snail.",
	},
	{
		Name:    "maintenance off",
		Meaning: "SetMaintenance off removes the marker.",
		World:   World{MaintenanceOn: true},
		Call:    Call{Maintenance: &Maintenance{}},
		Want:    Outcome{},
	},
	{
		Name:    "maintenance off when already off",
		Meaning: "Removing an absent marker is success.",
		Call:    Call{Maintenance: &Maintenance{}},
		Want:    Outcome{},
	},
}

// Want is the outcome the case expects of a runtime: its own when Differs
// names one, else the shared one.
func (c Case) WantFor(git bool) Outcome {
	if git && c.WantGit != nil {
		return *c.WantGit
	}
	if !git && c.WantDocker != nil {
		return *c.WantDocker
	}
	return c.Want
}
