package cmd

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math/big"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/compose"
	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/diskpolicy"
	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
	"github.com/statisticsnorway/statbus/cli/internal/hostrepair"
	"github.com/statisticsnorway/statbus/cli/internal/install"
	"github.com/statisticsnorway/statbus/cli/internal/installinput"
	"github.com/statisticsnorway/statbus/cli/internal/invariants"
	"github.com/statisticsnorway/statbus/cli/internal/maintenance"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
	"github.com/statisticsnorway/statbus/cli/internal/platform"
	"github.com/statisticsnorway/statbus/cli/internal/unitfloor"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
	"golang.org/x/term"
)

var (
	detectInstallState       = install.Detect
	recoverCrashedInstall    = runCrashRecovery
	checkInstallSigners      = checkSignersDone
	restoreGeneratedSettings = runGenerateEnv
	// settingsRestoredBeforeDetect records that .env was regenerated before
	// the step-table snapshot, so the snapshot cannot show what running
	// containers were started with.
	settingsRestoredBeforeDetect bool
	writeDetectionSupportBundle  = func(installDir string) (string, error) {
		path := filepath.Join(installDir, fmt.Sprintf("support-bundle-%s.txt", time.Now().UTC().Format("20060102-150405")))
		return path, writeSupportBundle(installDir, path, upgrade.TriggerInstall)
	}
	runInstallStepTableTestHook func() error
	// missingCredentialKeysBeforeInstall records identity keys that were absent before
	// the Credentials step filled them. It lets later database reconciliation
	// explain that a rotation was caused by a damaged/incomplete credentials
	// file, without treating an ordinary fresh install as an adoption.
	missingCredentialKeysBeforeInstall map[string]bool
)

var databaseIdentityCredentialKeys = []string{
	"POSTGRES_ADMIN_PASSWORD",
	"POSTGRES_APP_PASSWORD",
	"POSTGRES_AUTHENTICATOR_PASSWORD",
	"POSTGRES_NOTIFY_PASSWORD",
	"JWT_SECRET",
}

func snapshotMissingDatabaseCredentials(dir string) map[string]bool {
	missing := make(map[string]bool)
	credentials, err := dotenv.Load(filepath.Join(dir, ".env.credentials"))
	if err != nil {
		for _, key := range databaseIdentityCredentialKeys {
			missing[key] = true
		}
		return missing
	}
	for _, key := range databaseIdentityCredentialKeys {
		if value, ok := credentials.Get(key); !ok || value == "" {
			missing[key] = true
		}
	}
	return missing
}

// markTerminal is a thin wrapper over invariants.MarkTerminal that pins
// the projDir to the install dir. Every fail-fast guard site in this file
// calls markTerminal BEFORE returning the wrapped error, so install.sh
// can surface the invariant name in its SYSTEM UNUSABLE banner.
func markTerminal(installDir, name, observed string) {
	invariants.MarkTerminal(installDir, name, observed)
}

// installDiagnostic records pre-log state checks in the same file collected by
// the install support bundle. These checks run before ProgressLog is created.
func installDiagnostic(installDir, format string, args ...any) {
	path := filepath.Join(installDir, "tmp", "install-last-run-output.txt")
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		return
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		return
	}
	defer func() { _ = f.Close() }()
	_, _ = fmt.Fprintf(f, format+"\n", args...)
}

// installTTYPrompt shows only explicit questions when install.sh captures all
// other output in the support log. It writes a marker onto stdout, the SAME
// stream install.sh's step lines take, so the terminal filter can print the
// question after the running step. Writing /dev/tty directly raced that
// pipeline: the question overtook buffered step lines and appeared mid-step.
// Other CLI callers retain ordinary stdout and never see the marker.
func installTTYPrompt(format string, args ...any) {
	installTTYPromptLines(false, format, args...)
}

// installTTYPromptAnswer marks the final line of a question as the line the
// operator answers on. The terminal filter prints that line without a newline,
// so the typed answer appears after the question on the same line. A notice
// that merely precedes a question keeps the ordinary marker and its line
// ending.
func installTTYPromptAnswer(format string, args ...any) {
	installTTYPromptLines(true, format, args...)
}

func installTTYPromptLines(answer bool, format string, args ...any) {
	if os.Getenv("STATBUS_INSTALL_PROMPTS_TO_TTY") != "1" {
		return
	}
	message := fmt.Sprintf(format, args...)
	if !strings.HasSuffix(message, "\n") {
		message += "\n"
	}
	// Terminate any unmarked partial line already written to stdout (prompt()
	// writes the question before calling here). Without this the marker would
	// be glued to that line and the awk filter, which matches the marker at
	// the start of a record, would drop both.
	fmt.Print("\n")
	lines := strings.SplitAfter(message, "\n")
	last := -1
	for i, line := range lines {
		if line != "" {
			last = i
		}
	}
	for i, line := range lines {
		if line == "" {
			continue
		}
		if answer && i == last {
			fmt.Printf("INSTALL_PROMPT_ANSWER: %s\n", strings.TrimSuffix(line, "\n"))
			continue
		}
		fmt.Printf("INSTALL_PROMPT: %s", line)
	}
}

// thisLine returns the caller's source line number. Guard-site transcripts
// embed it so the stderr message always points at the real code location
// even as the file is edited — keeping the `install.go:NNN` anchor
// stable enough for support-bundle triage.
func thisLine() int {
	_, _, line, ok := runtime.Caller(1)
	if !ok {
		return 0
	}
	return line
}

// capturePanicInvariant is a deferred helper registered at the top of
// runInstall. It catches panics whose string form starts with
// "INVARIANT <name> violated:" (emitted by log.Panicf at bug-class
// assert sites — class=panic-regression) and writes the name to
// install-terminal.txt so install.sh's banner still has an anchor.
// The panic is re-raised so the Go runtime prints the stack trace
// and the process exits non-zero.
func capturePanicInvariant(installDir string) {
	r := recover()
	if r == nil {
		return
	}
	var msg string
	switch v := r.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = fmt.Sprintf("%v", v)
	}
	const prefix = "INVARIANT "
	if strings.HasPrefix(msg, prefix) {
		rest := strings.TrimPrefix(msg, prefix)
		if sp := strings.IndexByte(rest, ' '); sp > 0 {
			name := rest[:sp]
			observed := strings.TrimSpace(rest[sp:])
			markTerminal(installDir, name, observed)
		}
	}
	panic(r)
}

var nonInteractive bool

// stdinIsTerminal is a seam for the fresh-install input contract. A pipe is
// not itself a request for unattended mode: install.sh reattaches /dev/tty
// when one exists, and this check explains the remedy when no terminal exists.
var stdinIsTerminal = func() bool {
	fi, err := os.Stdin.Stat()
	return err == nil && fi.Mode()&os.ModeCharDevice != 0
}

// installPreflightRefusalError means install refused before taking the mutex or
// mutating the installation. install.sh maps its dedicated process exit code to
// a plain refusal instead of the SYSTEM UNUSABLE invariant-breach path.
type installPreflightRefusalError struct{ err error }

// installStateLoggedRefusalError marks a refusal already printed by logInstallState.
type installStateLoggedRefusalError struct{ error }

func (e *installPreflightRefusalError) Error() string { return e.err.Error() }
func (e *installPreflightRefusalError) Unwrap() error { return e.err }

func installPreflightRefusal(message string) error {
	return &installPreflightRefusalError{err: errors.New(message)}
}

// installSwappedProgramEnv is set by install.sh after it has placed the target
// program and checked out the target release, immediately before it runs
// ./sb install. A state-detection stop at that point did not leave the box
// untouched: only the delivery moved, not the running services or the database.
const installSwappedProgramEnv = "STATBUS_INSTALL_PROGRAM_AND_CHECKOUT_SWAPPED"

// installDetectionRefusal tells the operator what a detection stop did and did
// not change. install.sh has already swapped the program and checkout by the
// time it calls ./sb install, so claiming "nothing was changed" there is false
// and hides the fact that the box is already carrying the target release.
//
// installDetectionDatabaseHint names the next step when detection stopped
// because the database container is restarting: start-postgres.sh prints the
// action for a cluster it will not start, so the operator reads that log
// rather than the raw probe error, which never reaches them.
const installDetectionDatabaseHint = "If the database keeps restarting, its own log names what to do: cd ~/statbus && docker compose logs db."

func installDetectionRefusal(bundlePath string) error {
	if os.Getenv(installSwappedProgramEnv) == "1" {
		return fmt.Errorf("the install state could not be determined safely. The program and checkout are already at the target; the running services and the database were not changed. %s Run the same install command again: %s. If it stops again, send this file to StatBus support: %s", installDetectionDatabaseHint, diskpolicy.RerunCommand(), bundlePath)
	}
	return fmt.Errorf("the install state could not be determined safely; nothing was changed. %s Run the same install command again: %s. If it stops again, send this file to StatBus support: %s", installDetectionDatabaseHint, diskpolicy.RerunCommand(), bundlePath)
}

type stdinNotTerminalError struct{}

func (stdinNotTerminalError) Error() string { return installinput.StdinNotTerminalMessage }

// trustGitHubUser is set by --trust-github-user to auto-trust a GitHub user's
// signing key during install. This runs trust-key add non-interactively before
// the step table, so cloud.sh can pass it through for fleet-wide key repair.
var trustGitHubUser string
var signerPromptAnswered bool
var signerPromptAccepted bool

// signerPromptDeclined records an explicit "n" at the signer prompt, as
// distinct from a key fetch that failed (which stays non-fatal).
var signerPromptDeclined bool

// postUpgradeFixup signals that this install invocation is a post-upgrade
// fixup spawned by the upgrader itself. It is NOT a user-facing flag —
// operators must never pass it. The service at service.go:executeUpgrade sets
// both this CLI flag and STATBUS_POST_UPGRADE_FIXUP=1 env var on its child
// exec; either triggers the mutex bypass in runInstall.
var postUpgradeFixup bool

var installCmd = &cobra.Command{
	Use:           "install",
	Short:         "Install or resume StatBus installation",
	GroupID:       operationsGroupID,
	SilenceErrors: true,
	SilenceUsage:  true,
	// install is part of the recovery surface — its job is to fix the
	// stale-binary state. stalenessGuard rebuilds + re-execs instead of
	// hard-failing when this annotation is present. See cli/cmd/root.go.
	Annotations: map[string]string{"selfheal": "true"},
	Long: `Sets up or repairs this box at the version on disk.

Probes the install state and routes:

  - Fresh directory         → runs the install step-table.
  - Existing install        → idempotent config-refresh (safe to re-run).
  - Scheduled upgrade row   → dispatches the upgrade inline through the
                              same pipeline the upgrader uses (backup,
                              checkout, migrate, restart, health-check,
                              rollback on failure).
  - Crashed upgrade flag    → reconciles, re-probes, re-dispatches.
  - Live upgrade running    → refuses (points at journalctl).
  - Pre-1.0 database        → refuses (points at the manual upgrade path).

Optional certificate input (standalone mode only): hand the installer your
own TLS certificate and a fresh install is born serving it, through the same
code path as ./sb cert install:

  STATBUS_TLS_CERT_FILE=/path/fullchain.pem STATBUS_TLS_KEY_FILE=/path/privkey.pem
  STATBUS_TLS_PFX_FILE=/path/cert.pfx STATBUS_TLS_PFX_PASSWORD=...

Without STATBUS_TLS_PFX_PASSWORD a PFX password is prompted on a terminal.
Interactively, a standalone fresh install also asks whether you have a
certificate; answering no keeps automatic Let's Encrypt. Private and
development modes refuse certificate input.

On Kubernetes (--k8s, or detected: see sb platform) the same command has
two places. On a workstation with kubectl it installs the site from this
checkout: the settings as above, then seals them into the site repository,
places the Secrets and ConfigMaps in the namespace, checks the cluster team's sb k8s cluster-setup, and waits until
the statbus-upgrader pod reports this version installed
(doc/kubernetes-install.md, Install). In that pod, the site's host, it
installs StatBus as on a server.

install NEVER changes which version is on disk. To change the version:

  - ./sb upgrade apply <target> — upgrade (or downgrade) this box to an
                                exact version, performed by the upgrader.
  - install.sh                — a fresh install of a chosen release:

  curl -fsSL https://statbus.org/install.sh | bash`,
	RunE: func(cmd *cobra.Command, args []string) error {
		// installCmd silences Cobra's error print (runInstall reports its
		// own), so the platform's choice and the Kubernetes install print
		// their errors here. The upgrade's own post-upgrade fixup installs
		// where its upgrader runs, so only the pod's variable decides it
		// (platform.InUpgraderPod); an operator's install detects.
		k8sHere, err := platform.InUpgraderPod(), error(nil)
		if !postUpgradeFixup {
			k8sHere, err = kubernetesHere()
		}
		if err != nil {
			if p, ok := askInstallPlatform(); ok {
				k8sHere, err = p == platform.Kubernetes, nil
			}
		}
		if err != nil {
			_, _ = fmt.Fprintf(cmd.ErrOrStderr(), "Error: %v\n", err)
			return err
		}
		if k8sHere {
			err := installK8sPath()
			if err != nil {
				_, _ = fmt.Fprintf(cmd.ErrOrStderr(), "Error: %v\n", err)
			}
			return err
		}
		err = installServerPath()
		if err != nil {
			reportInstallFailure(cmd.ErrOrStderr(), err)
		}
		return err
	},
}

// installServerPath and installK8sPath are sb install's two platform paths
// (installCmd picks one through internal/platform); variables so a test can
// observe which one a flag chose.
var (
	installServerPath = runInstall
	installK8sPath    = installKubernetes
)

// askInstallPlatform asks the platform where detection found both a
// server and a Kubernetes workstation, as install.sh asks it, and makes the
// answer the process's platform (as --server or --k8s would). Only an
// interactive install asks; --non-interactive keeps detection's error,
// which names the flags.
func askInstallPlatform() (platform.Platform, bool) {
	c, _ := platform.Current()
	if c.Detection == nil || !c.Detection.Ambiguous || nonInteractive || !stdinIsTerminal() {
		return "", false
	}
	fmt.Println("This machine looks like both a server and a Kubernetes workstation:")
	for _, e := range c.Detection.Evidence {
		fmt.Println("  " + e)
	}
	fmt.Println("Where will StatBus run?")
	fmt.Println("  server: on this computer, with Docker")
	fmt.Println("  k8s: on a Kubernetes cluster, installed from this workstation with kubectl")
	for {
		switch prompt("Platform (server/k8s)", "") {
		case "server":
			platform.Force(platform.Server)
			return platform.Server, true
		case "k8s":
			platform.Force(platform.Kubernetes)
			return platform.Kubernetes, true
		}
	}
}

// reportInstallFailure is the operator boundary for runInstall's error. The
// raw error goes to the installation diagnostics file (crash-recovery errors
// return before the run log exists, so this is their only record). The
// terminal gets product-authored text only: a state line already printed, a
// preflight remedy, a named upgrade refusal with its fixed cause/fix, or the
// generic line.
func reportInstallFailure(w io.Writer, err error) {
	if dir, dirErr := installProjectDir(); dirErr == nil {
		// One fail-closed record for every returned install failure. Keep raw
		// errors out of this record: failures can contain command arguments or
		// broken credential-file contents, and the detailed diagnostic directly
		// below is collected separately under the support-log redaction policy.
		installDiagnostic(dir, "install_failed_no_row: class=%s", installFailureClass(err))
		installDiagnostic(dir, "Installation stopped: %v", err)
		defer func() {
			_, _ = fmt.Fprintf(w, "Installation diagnostics: %s\n", filepath.Join(dir, "tmp", "install-last-run-output.txt"))
		}()
	}
	printInstallFailure(w, err)
}

func installFailureClass(err error) string {
	var preflight *installPreflightRefusalError
	var logged *installStateLoggedRefusalError
	if errors.As(err, &preflight) {
		return "preflight"
	}
	if errors.As(err, &logged) {
		return "state-refusal"
	}
	return "step"
}

// printInstallFailure renders runInstall's error for the operator.
func printInstallFailure(w io.Writer, err error) {
	var preflight *installPreflightRefusalError
	var logged *installStateLoggedRefusalError
	if errors.As(err, &logged) {
		// The state line already contains the actionable refusal.
	} else if refusal, ok := installRefusal(err); ok {
		printInstallRefusal(w, refusal)
	} else if errors.As(err, &preflight) {
		_, _ = fmt.Fprintln(w, preflight.Error())
	} else if site := (*advertisedSiteError)(nil); errors.As(err, &site) {
		_, _ = fmt.Fprintln(w, "The installation stopped before it could finish. Check the installation log, correct the problem, then run: "+diskpolicy.RerunCommand())
		guidance := advertisedSiteGuidance(site.reason)
		_, _ = fmt.Fprintln(w, "INSTALL_CAUSE: "+guidance.cause)
		_, _ = fmt.Fprintln(w, "INSTALL_FIX: "+guidance.fix)
	} else {
		_, _ = fmt.Fprintln(w, "The installation stopped before it could finish. Check the installation log, correct the problem, then run: "+diskpolicy.RerunCommand())
	}
}

func init() {
	installCmd.Flags().BoolVar(&nonInteractive, "non-interactive", false,
		"Run without prompts (fresh installs require STATBUS_ENV_CONFIG)")
	installCmd.Flags().StringVar(&trustGitHubUser, "trust-github-user", "",
		"Auto-trust this GitHub user's signing key (non-interactive, for scripted installs)")
	installCmd.Flags().BoolVar(&postUpgradeFixup, "post-upgrade-fixup", false,
		"Internal: set by the upgrader when spawning install as a post-upgrade fixup. Operators must not pass this.")
	// Hide the internal flag from --help; it's a contract between service and child install, not a user-facing knob.
	_ = installCmd.Flags().MarkHidden("post-upgrade-fixup")
	rootCmd.AddCommand(installCmd)
}

// step represents one installation step with an idempotency check.
type step struct {
	name  string
	check func(dir string) bool // returns true if step is already done
	run   func(dir string) error
}

// executeInstallStep is the single production path from a step's done-check to
// its runner. Tests use this same boundary so ordering assertions cannot pass
// while the real step loop bypasses them.
func executeInstallStep(s step, dir string, beforeRun func()) (alreadyDone bool, err error) {
	if s.check(dir) {
		return true, nil
	}
	beforeRun()
	return false, s.run(dir)
}

type upgradeDaemonFinalAction string

const (
	upgradeDaemonNoAction upgradeDaemonFinalAction = ""
	upgradeDaemonStart    upgradeDaemonFinalAction = "start"
	upgradeDaemonRestart  upgradeDaemonFinalAction = "restart"
)

func mergeUpgradeDaemonFinalAction(current, requested upgradeDaemonFinalAction) upgradeDaemonFinalAction {
	if current == upgradeDaemonRestart || requested == upgradeDaemonRestart {
		return upgradeDaemonRestart
	}
	if current == upgradeDaemonStart || requested == upgradeDaemonStart {
		return upgradeDaemonStart
	}
	return upgradeDaemonNoAction
}

// acquireOrBypass enforces the install ↔ upgrader mutual exclusion.
//
// Both the upgrader and `./sb install` acquire the same marker file
// (tmp/upgrade-in-progress.json) via acquireFlock — O_CREATE|O_RDWR +
// flock(LOCK_EX|LOCK_NB); the kernel advisory lock guarantees one holder and
// auto-releases on fd close, so a crash never leaves a stale lock. The Holder field distinguishes
// service-vs-install ownership; recoverFromFlag uses Holder to decide
// what cleanup is needed when a writer crashed (DB reconciliation for
// service, file-removal-only for install).
//
// When `bypass` is true, the caller is the upgrader's own
// post-upgrade fixup — the parent service already holds the flag, so the
// child install neither acquires nor releases. Otherwise:
//   - No flag → atomic acquire succeeds; returns a release function the
//     caller must defer.
//   - Flag exists, flock held (live) → returns a formatted error guiding the
//     operator to wait (with the `lsof` hint).
//   - Flag exists, flock free (crashed) → unreachable: install.Detect returns
//     StateCrashedUpgrade before acquireOrBypass is called, so the
//     stale-flag path is handled by RecoverFromFlag, not here.
//
// Returns (releaseFunc, nil) on success; (nil-no-op, err) on contention.
func acquireOrBypass(installDir string, bypass bool, adopted *upgrade.FlagLock) (release func(), err error) {
	if bypass {
		// Verify-only diagnostic — the bypass child neither acquires nor
		// releases the mutex. Three cases:
		//   1. Flag present → an upgrade is mid-flight and holds it; print the
		//      holder for the audit log (e.g. a fixup racing an unrelated install).
		//   2. Flag absent + STATBUS_POST_UPGRADE_FIXUP=1 → the EXPECTED steady
		//      state: the upgrader spawned us as its post-completion fixup,
		//      and applyNewSbUpgrading removes the upgrade flag BEFORE running this fixup
		//      (rune-stuck-fix A, service.go). The absent flag is by design — not
		//      an anomaly — so proceed quietly, no invariant.
		//   3. Flag absent + no env signature → GENUINE misuse: the bare internal
		//      flag was hand-passed. Audit it (A17) and proceed (harmless; the
		//      step-table is idempotent).
		if flag, rerr := upgrade.ReadFlagFile(installDir); rerr == nil && flag != nil {
			fmt.Printf("Upgrade mutex bypass honored (--post-upgrade-fixup). Flag holder=%s, invoked_by=%s.\n",
				flag.Holder, flag.InvokedBy)
		} else if os.Getenv("STATBUS_POST_UPGRADE_FIXUP") == "1" {
			fmt.Println("Post-upgrade fixup: upgrade already completed and cleared its flag — proceeding (expected).")
		} else {
			// A17: OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED (unexpected-bypass).
			// Genuine misuse ONLY — the legitimate post-completion fixup carries
			// the STATBUS_POST_UPGRADE_FIXUP env signature handled just above. Here
			// the bare --post-upgrade-fixup flag was passed by hand with no upgrade
			// in flight; this flag is the upgrader's contract with its own
			// child and operators must never pass it.
			log.Printf(
				"INVARIANT OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED violated (A17 — unexpected-bypass): --post-upgrade-fixup passed by hand (no STATBUS_POST_UPGRADE_FIXUP env signature) and no upgrade flag found; this flag is internal — do not pass it. Proceeding (install.go:%d, pid=%d)",
				thisLine(), os.Getpid())
		}
		return func() {}, nil
	}
	if adopted != nil {
		return func() {}, nil
	}

	invokedBy := "operator"
	if u := os.Getenv("USER"); u != "" {
		invokedBy = "operator:" + u
	}
	lock, err := upgrade.AcquireInstallFlag(installDir, invokedBy)
	if err != nil {
		return nil, err
	}
	// Keep the FlagLock alive until the install completes. The returned
	// closure is deferred by the caller (runInstall) so normal exit and
	// all error paths release the flock. Crash-exit releases it via
	// kernel fd teardown.
	return func() { upgrade.ReleaseInstallFlag(lock) }, nil
}

// Signer trust must precede upgrade dispatch but follow safe classification.
// An unclassifiable probe result must never cause a config write.
func preflightInstallSigner(installDir string) {
	if trustGitHubUser == "" {
		return
	}
	cfgPath := filepath.Join(installDir, ".env.config")
	if _, err := os.Stat(cfgPath); err != nil {
		return
	}
	if checkInstallSigners(installDir) {
		fmt.Println("Trusted signer already configured and verified — skipping GitHub fetch")
		return
	}
	f, err := dotenv.Load(cfgPath)
	if err != nil {
		return
	}
	fmt.Printf("Trusting GitHub user %s (--trust-github-user)...\n", trustGitHubUser)
	if err := trustSignerNonInteractive(trustGitHubUser, f); err != nil {
		log.Printf("Could not trust %s (continuing, operator may add manually): %v", trustGitHubUser, err)
	} else if err := f.Save(); err != nil {
		log.Printf("Could not save .env.config after adding trusted signer: %v", err)
	}
}

const firstInstallSignerPending = ".first-install-signer-pending"

func signerPreflightRequired(dir string, state install.State) bool {
	// DB reachability and missing credentials are not installation provenance.
	// Only configuration creation writes this marker, and the signer step
	// removes it before an installation can finish. Older boxes without it
	// fail closed, even if their DB has disappeared.
	if state != install.StateFresh && state != install.StateHalfConfigured && state != install.StateDBUnreachable && state != install.StateFreshDBIncomplete {
		return true
	}
	_, err := os.Stat(filepath.Join(dir, firstInstallSignerPending))
	return err != nil
}

// runInstall is the entry point for `./sb install`. It is safe to run while
// an upgrader is active on the same host because of the mutex check
// below: if the upgrader has written tmp/upgrade-in-progress.json
// (which it does before any destructive step in executeUpgrade), this function
// refuses to proceed. The only exception is the service's own post-upgrade
// fixup, which passes --post-upgrade-fixup / STATBUS_POST_UPGRADE_FIXUP=1
// to signal "I am the upgrader's own post-completion fixup, not a
// conflicting actor."
func adoptInheritedMutexes(installDir string) (adoptedInstallLock, adoptedUpgradeLock *upgrade.FlagLock) {
	installFD, installToken := os.Getenv(upgrade.InstallMutexFDEnv), os.Getenv(upgrade.InstallMutexTokenEnv)
	upgradeFD, upgradeToken := os.Getenv("STATBUS_UPGRADE_MUTEX_FD"), os.Getenv("STATBUS_UPGRADE_MUTEX_TOKEN")
	for _, name := range []string{upgrade.InstallMutexFDEnv, upgrade.InstallMutexTokenEnv, "STATBUS_UPGRADE_MUTEX_FD", "STATBUS_UPGRADE_MUTEX_TOKEN"} {
		_ = os.Unsetenv(name)
	}
	installAttempted := installFD != "" || installToken != ""
	adoptUpgrade := upgrade.AdoptInheritedRecoveryFlagDescriptor
	if installAttempted {
		// Stale upgrade metadata must not turn a valid fresh INSTALL handoff
		// into pre-existing install recovery. Service upgrades still route first.
		adoptUpgrade = func(dir, fd string, attempted bool) (*upgrade.FlagLock, bool, error) {
			return upgrade.AdoptInheritedFlagDescriptor(dir, fd, attempted, upgrade.HolderService)
		}
	}
	if lock, attempted, adoptErr := adoptUpgrade(installDir, upgradeFD, upgradeFD != "" || upgradeToken != ""); attempted {
		if adoptErr != nil {
			log.Printf("Ignoring inherited upgrade mutex handoff: %v", adoptErr)
		} else {
			adoptedUpgradeLock = lock
			fmt.Println("Continuing with the inherited upgrade mutex across the binary handoff.")
		}
	}
	if adoptedUpgradeLock == nil {
		if lock, attempted, adoptErr := upgrade.AdoptInheritedFlagDescriptor(installDir, installFD, installAttempted, upgrade.HolderInstall); attempted {
			if adoptErr != nil {
				log.Printf("Ignoring inherited install mutex handoff: %v", adoptErr)
			} else {
				adoptedInstallLock = lock
				fmt.Println("Adopted the upgrade mutex inherited from install.sh.")
			}
		}
	}
	if adoptedUpgradeLock == nil && adoptedInstallLock == nil && installAttempted {
		if lock, _, err := upgrade.AdoptInheritedRecoveryFlagDescriptor(installDir, upgradeFD, upgradeFD != "" || upgradeToken != ""); err == nil {
			adoptedUpgradeLock = lock
		}
	}
	return adoptedInstallLock, adoptedUpgradeLock
}

// holdBeforeSeedForTest is a regression seam for the install-recovery
// scenario 5-install-database-route-interrupted. That scenario interrupts the
// database route after Services and before Seed. A watcher racing the step
// log cannot hit that window reliably: the window is a few seconds and image
// pulls before it take minutes. When STATBUS_INSTALL_TEST_HOLD_BEFORE_SEED
// names a file, the installer prints a fixed line, then waits (at most ten
// minutes) until that file exists, so the scenario acts at exactly this point.
// Unset or empty: no effect. Production installs never set it. Only an
// absolute file path activates it; any other value is refused, so a stray
// value cannot stall an install. While active it announces itself on stdout
// and stderr.
func holdBeforeSeedForTest() error {
	release := os.Getenv("STATBUS_INSTALL_TEST_HOLD_BEFORE_SEED")
	if release == "" {
		return nil
	}
	if !filepath.IsAbs(release) {
		return fmt.Errorf("STATBUS_INSTALL_TEST_HOLD_BEFORE_SEED must be an absolute file path (test seam), got %q; unset it for a normal install", release)
	}
	fmt.Fprintf(os.Stderr, "WARNING: test seam STATBUS_INSTALL_TEST_HOLD_BEFORE_SEED is set: the install pauses before Seed until %s exists\n", release)
	fmt.Printf("INSTALL_TEST_HOLD: before Seed, waiting for %s\n", release)
	deadline := time.Now().Add(10 * time.Minute)
	for time.Now().Before(deadline) {
		if _, err := os.Stat(release); err == nil {
			fmt.Println("INSTALL_TEST_HOLD: released")
			return nil
		}
		time.Sleep(200 * time.Millisecond)
	}
	return fmt.Errorf("test hold before Seed: %s did not appear within 10 minutes", release)
}

func runInstall() (installErr error) {
	// Pure/local regression seam for installer Git diagnostics. Production
	// invocations never set this variable.
	if mode := os.Getenv("STATBUS_INSTALL_TEST_GIT_ERROR"); mode != "" {
		return runCmd("git", "statbus-install-test-git-error", mode)
	}
	settingsRestoredBeforeDetect = false
	previousAnswered, previousAccepted, previousDeclined := signerPromptAnswered, signerPromptAccepted, signerPromptDeclined
	signerPromptAnswered, signerPromptAccepted, signerPromptDeclined = false, false, false
	defer func() {
		signerPromptAnswered, signerPromptAccepted, signerPromptDeclined = previousAnswered, previousAccepted, previousDeclined
	}()
	// Resolve once, before fresh setup or existing-install recovery dispatch.
	effectiveTrust, err := installinput.ResolveTrust(trustGitHubUser, "")
	if err != nil {
		return err
	}
	previousTrust := trustGitHubUser
	trustGitHubUser = effectiveTrust
	defer func() { trustGitHubUser = previousTrust }()
	// The upgrader spawns `./sb install` as its post-completion fixup
	// with --post-upgrade-fixup + STATBUS_POST_UPGRADE_FIXUP=1. Either signal
	// marks this a fixup child: it bypasses the install↔upgrade mutex (the
	// service owns it / has already cleared it) and skips state detection,
	// row-authoring, and log creation below. Computed once here so the banner
	// and the mutex section agree.
	bypass := postUpgradeFixup || os.Getenv("STATBUS_POST_UPGRADE_FIXUP") == "1"

	// The application user owns the installation; see diskpolicy.RootRefusal.
	if os.Geteuid() == 0 {
		return installPreflightRefusal(diskpolicy.RootRefusal(diskpolicy.RerunCommand()))
	}

	// Self-identifying banner: the post-completion fixup is a legitimately
	// separate `./sb install` process (distinct pid) nested at the tail of an
	// upgrade — label it so the log does not read as a second independent install.
	if bypass {
		fmt.Println("StatBus Post-Upgrade Install Fixup")
		fmt.Println("==================================")
	} else {
		fmt.Println("StatBus Installation")
		fmt.Println("====================")
	}
	fmt.Println()

	// Resolve project dir early — the upgrade-in-progress flag lives under it.
	installDir, err := installProjectDir()
	if err != nil {
		return installPreflightRefusal(err.Error())
	}
	adoptedInstallLock, adoptedUpgradeLock := adoptInheritedMutexes(installDir)
	defer func() {
		adoptedInstallLock.Close()
		adoptedUpgradeLock.Close()
	}()
	// Before anything opens a run log on an existing checkout: bring what an
	// earlier release left for Caddy into the maintenance folder (see
	// maintenance.MoveIntoFolder). A fresh install has no checkout yet, and
	// the clone needs an empty folder, so the Directories step creates it.
	if _, statErr := os.Stat(filepath.Join(installDir, ".git")); statErr == nil {
		if err := maintenance.MoveIntoFolder(installDir); err != nil {
			return fmt.Errorf("move into the maintenance folder %s: %w", maintenance.Dir(installDir), err)
		}
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return fmt.Errorf("cannot determine home directory (HOME unset?): %w", err)
	}

	if !bypass {
		if adoptedUpgradeLock != nil {
			flag, readErr := upgrade.ReadFlagFile(installDir)
			if readErr != nil {
				return fmt.Errorf("inspect inherited recovery marker: %w", readErr)
			}
			if flag != nil && flag.Holder == upgrade.HolderInstall && flag.Trigger == "restart" {
				profile := "all"
				if flag.Restart != nil {
					profile = flag.Restart.Profile
				}
				lock := adoptedUpgradeLock
				adoptedUpgradeLock = nil
				if err := restartServicesInDirWithLock(installDir, profile, lock); err != nil {
					return &installPreflightRefusalError{err: err}
				}
			}
		}
		if err := upgrade.CheckRestartBarrier(installDir); err != nil {
			flag, readErr := upgrade.ReadFlagFile(installDir)
			if readErr == nil && flag != nil && flag.Trigger == "restart" && flag.Restart != nil {
				fmt.Println("A previous restart did not finish. Checking whether it is still running.")
				if upgrade.IsFlockHeld(installDir) {
					return &installPreflightRefusalError{err: upgrade.LiveInstallHolderRefusal(flag)}
				}
				if resumeErr := restartServicesInDir(installDir, flag.Restart.Profile); resumeErr == nil {
					fmt.Println("The previous restart finished. Continuing installation.")
				} else {
					return &installPreflightRefusalError{err: fmt.Errorf("a restart is still running, or its services could not be restored. Wait for it to finish, then run the same install command again: %s", diskpolicy.RerunCommand())}
				}
			} else {
				installDiagnostic(installDir, "Restart check failed: %v", err)
				bundlePath, bundleErr := writeDetectionSupportBundle(installDir)
				if bundleErr != nil {
					installDiagnostic(installDir, "Could not create support bundle for restart check: %v", bundleErr)
					bundlePath = filepath.Join(installDir, "tmp", "install-last-run-output.txt")
				}
				outsideFix := "check whether a previous restart is still running"
				if strings.Contains(err.Error(), "retry with ./sb restart all") {
					outsideFix = "wait for the restart to finish or run ./sb restart all to restore services"
				}
				return &installPreflightRefusalError{err: fmt.Errorf("the installation cannot continue until its previous restart has finished; %s. Then run %s. If it stops again, send this file to StatBus support: %s", outsideFix, diskpolicy.RerunCommand(), bundlePath)}
			}
		}
	}

	// Validate first-install input before any services, signer network requests,
	// state probing or filesystem writes. Repair and internal fixup preserve their
	// already-installed configuration rather than re-importing questionnaire input.
	if err := validateFreshInstallInput(installDir, bypass); err != nil {
		return &installPreflightRefusalError{err: err}
	}

	// STATBUS-298: surface a config-refusal marker if the last daemon start
	// (or a prior ./sb install) refused with a deterministic, non-retriable
	// configuration ambiguity. On a real installation this command is the
	// operator's only lever, so a refusal they cannot reach through it is a
	// refusal they cannot act on. Read-only here — the marker is CLEARED by
	// whichever start next succeeds (the daemon's Run() pre-flight, or the
	// step-table's own config generate later in this command), never here;
	// printing it is not the same as concluding anything about it.
	if marker, err := upgrade.ReadConfigRefusalMarker(installDir); err != nil {
		// Log-only breadcrumb (TestNoSilentNotesInInstall, cli/cmd/install_test.go):
		// a marker the operator cannot even read is not a condition this
		// command can act on or should refuse over — install proceeds exactly
		// as it would with no marker at all.
		log.Printf("could not read the config-refusal marker (%v) — continuing", err)
	} else if marker != nil {
		fmt.Println("⚠ The last start of the upgrader refused its configuration:")
		fmt.Println()
		// The stored message is untrusted data and may span lines. Keep it as
		// ONE quoted line under a prefix no terminal-filter rule admits, so it
		// reaches the installation diagnostics file but never the operator's
		// terminal through an allowlisted prefix (review3-state-lines #1).
		fmt.Printf("INSTALL_LOG_CONFIG_REFUSAL: refused_at=%s message=%q\n", marker.RefusedAt.Format(time.RFC3339), marker.Message)
		fmt.Println()
		fmt.Println("If this run below fixes the config, the marker clears automatically.")
		fmt.Println()
	}

	// Register the panic-capturing defer FIRST so it runs LAST during unwind
	// and catches panics from every later defer, including the post-completion
	// block. Any `INVARIANT X violated: ...` panic (class=panic-regression,
	// e.g., A6) gets its name written to install-terminal.txt before the Go
	// runtime prints the stack trace.
	defer capturePanicInvariant(installDir)

	// === Upgrade mutex acquire ===
	// Atomically claim tmp/upgrade-in-progress.json (Holder="install") via
	// acquireOrBypass below so any other actor — running the upgrader,
	// another install — sees us and aborts. ReleaseInstallFlag in defer cleans
	// up on every exit path. The ONLY caller allowed to bypass is the upgrade
	// service's own post-completion fixup (service.go:applyNewSbUpgrading →
	// runInstallFixup, with --post-upgrade-fixup + STATBUS_POST_UPGRADE_FIXUP=1);
	// `bypass` was computed at the top of runInstall. By the time that fixup
	// runs, applyNewSbUpgrading has already removed the flag — acquireOrBypass treats
	// that (absent flag + env signature) as the expected steady state.

	// === State detection + dispatch ===
	// Detect reads the install directory + DB to classify the install state.
	// In the bypass path the parent upgrader already knows the state; skip
	// detection to avoid probing the DB mid-upgrade.
	//
	// Dispatch policy:
	//   StateLiveUpgrade      → refuse BEFORE acquireOrBypass so the message
	//                           is an authoritative refusal, not a flock error.
	//   StateScheduledUpgrade → hand off to executeUpgrade using the adopted
	//                           install mutex when present. writeUpgradeFlag
	//                           changes that held record to HolderService without
	//                           a gap; callers without a handoff acquire there.
	//   StateCrashedUpgrade   → run RecoverFromFlag (clears stale flag,
	//                           reconciles the DB row), re-detect, re-dispatch.
	//                           The re-detect may land us in any other state.
	//   StateLegacyNoUpgradeTable → refuse with a pointer to #65.6 (the
	//                           pre-1.0 cascade lands there).
	//   StateFreshDBIncomplete → a fresh install that stopped after the
	//                           database was created: fall through to the
	//                           step-table, which continues with Seed and
	//                           Migrations.
	//   all other states      → fall through to acquireOrBypass + step-table.
	// Detection must precede mutating preflights. An unknown probe result
	// cannot safely authorize signer changes or session cleanup.

	var detectedState install.State
	if !bypass {
		if err := restoreSettingsBeforeDetect(installDir); err != nil {
			return err
		}
		var state install.State
		var detail *install.Detail
		var derr error
		switch {
		case adoptedUpgradeLock != nil:
			state, detail, derr = install.DetectHoldingUpgradeFlag(installDir, version)
		case adoptedInstallLock != nil:
			state, detail, derr = install.DetectHoldingInstallFlag(installDir, version)
		default:
			state, detail, derr = detectInstallState(installDir, version)
		}
		if derr != nil {
			if !errors.Is(derr, install.ErrDatabaseUnavailable) {
				installDiagnostic(installDir, "State detection failed: %v", derr)
				bundlePath, bundleErr := writeDetectionSupportBundle(installDir)
				if bundleErr != nil {
					installDiagnostic(installDir, "Could not create support bundle for detection: %v", bundleErr)
					bundlePath = filepath.Join(installDir, "tmp", "install-last-run-output.txt")
				}
				return &installPreflightRefusalError{err: installDetectionRefusal(bundlePath)}
			}
			// Only a positively identified database connection failure permits
			// repair through the step table. Unknown errors fail closed above.
			if !signerPreflightRequired(installDir, install.StateDBUnreachable) {
				if err := importPendingSignerConsent(installDir); err != nil {
					return &installPreflightRefusalError{err: err}
				}
			}
			preflightInstallSigner(installDir)
			installDiagnostic(installDir, "State detection failed because the database is unavailable: %v", derr)
			fmt.Println("No StatBus database is running yet; continuing with the installation.")
		} else {
			// Cleanup and signer trust still precede dispatch (which can return
			// early for scheduled/crashed upgrades), but only after classification.
			if checkDBHealthy(installDir) && !checkSessionsClean(installDir) {
				if err := cleanOrphanSessions(installDir); err != nil {
					log.Printf("Post-detect cleanOrphanSessions: %v", err)
				}
			}
			if !signerPreflightRequired(installDir, state) {
				if err := importPendingSignerConsent(installDir); err != nil {
					return &installPreflightRefusalError{err: err}
				}
			}
			preflightInstallSigner(installDir)
			detectedState = state
			logInstallState(installDir, state, detail, adoptedUpgradeLock != nil)
			// Safe takeover (STATBUS-039): a live flock + a crash-looping
			// unit is not a progressing upgrade — it is a wedge cycling
			// through watchdog kills (rune: NRestarts=10229 over 18 days),
			// and the operator's `./sb install` must FIX it, not lose a
			// timing lottery against the ~30s RestartSec dead windows.
			// Reclassify to crashed-upgrade and proceed: runCrashRecovery's
			// SIGKILL-class quiesce (stopRestartUpgradeUnit) kills the loop
			// holder — never SIGTERM, which would fire the in-flight
			// upgrade's rollback handler — and recovery then owns the flag.
			// A genuinely progressing upgrade (low restart count) keeps the
			// refusal below; any probe failure also falls through to it.
			if state == install.StateLiveUpgrade {
				if _, looping := upgradeUnitCrashLooping(installDir); looping {
					state = install.StateCrashedUpgrade
					detectedState = state
				}
			}
			if state == install.StateCrashedUpgrade {
				// STATBUS-180: fire the daemon-restart closure DEFERRED at this
				// dispatch's conclusion (runInstall's own return), not inside
				// runCrashRecovery itself — a same-dispatch re-attempt below
				// (StateRestoreReattemptable → ReattemptRestore) stops/restores
				// the DB containers, and starting the daemon before that races
				// its boot-migrate against the mid-teardown DB. Registered here,
				// before the runCrashRecovery call, so it still fires even when
				// recovery itself returns an error (the re-parked case sets
				// recovered=true on an error return — a degraded box must still
				// get its daemon back, since that daemon is how it receives the
				// eventual fix release) — covering every RETURN path below,
				// including a failed re-attempt. ONE non-return exit skips it:
				// an inline scheduled-upgrade dispatch's syscall.Exec handoff
				// replaces the process and fires no defers — compensated, not
				// covered: the inline upgrade restarts the unit itself at
				// completion, a mid-exec crash leaves the flag so the next
				// install hands the closure up again, and the daemon staying
				// down through the inline dispatch is deliberate claim-race
				// avoidance (STATBUS-180 comment #2).
				var restartIfRecovered func()
				defer func() {
					if restartIfRecovered != nil {
						restartIfRecovered()
					}
				}()
				var recoveryErr error
				if adoptedUpgradeLock != nil {
					// Ownership of the adopted lock passes to crash recovery,
					// which installs it on its Service and releases it there.
					lock := adoptedUpgradeLock
					adoptedUpgradeLock = nil
					recoveryErr = runCrashRecoveryWithLock(installDir, &restartIfRecovered, lock)
				} else {
					recoveryErr = recoverCrashedInstall(installDir, &restartIfRecovered)
				}
				if recoveryErr != nil {
					return fmt.Errorf("crash recovery: %w", recoveryErr)
				}
				// Recovery removed the flag; the re-probe needs the route too.
				if err := restoreSettingsBeforeDetect(installDir); err != nil {
					return err
				}
				state, detail, derr = detectInstallState(installDir, version)
				if derr != nil {
					// Same rule as the first look: only a positively identified
					// "no database" continues, through the step table, which
					// starts it. An install interrupted before Services has no
					// database container yet (STATBUS-572).
					if !errors.Is(derr, install.ErrDatabaseUnavailable) {
						return fmt.Errorf("re-detect after recovery: %w", derr)
					}
					if !signerPreflightRequired(installDir, install.StateDBUnreachable) {
						if err := importPendingSignerConsent(installDir); err != nil {
							return &installPreflightRefusalError{err: err}
						}
					}
					preflightInstallSigner(installDir)
					installDiagnostic(installDir, "State after recovery: database unavailable: %v", derr)
					fmt.Println("No StatBus database is running yet; continuing with the installation.")
					state, detail = install.StateDBUnreachable, &install.Detail{CurrentVersion: version, TargetVersion: version}
					detectedState = state
				} else {
					detectedState = state
					// A stale install-held flag masks first-install provenance at the
					// initial probe. Only after recovery removes it can Detect see the
					// unfinished database. Import consent from the answer file now,
					// under the same marker-and-state gate as ordinary repair.
					if !signerPreflightRequired(installDir, state) {
						if err := importPendingSignerConsent(installDir); err != nil {
							return &installPreflightRefusalError{err: err}
						}
						preflightInstallSigner(installDir)
					}
					installDiagnostic(installDir, "State after recovery: %s (target=%s)", state, detail.TargetVersion)
					fmt.Println("Recovery finished. Checking the installation again.")
					logInstallState(installDir, state, detail, false)
				}
			}
			if handled, err := dispatchInstallStateWithLock(installDir, state, detail, adoptedInstallLock); handled {
				if state == install.StateScheduledUpgrade || state == install.StateRestoreReattemptable {
					adoptedInstallLock = nil
				}
				// logInstallState already printed these refusals' remedy
				// (wait for the running upgrade; follow the manual path).
				if err != nil && (state == install.StateLiveUpgrade || state == install.StateLegacyNoUpgradeTable) {
					return &installStateLoggedRefusalError{err}
				}
				return err
			}
		}
	}

	// Pre-flight: require a signer on completed installations, but not on an
	// interrupted first install. Config is written before port preflight and
	// signer setup happens later, so .env.config alone does not prove that
	// signer approval was ever reached. The step table handles these states.
	if !bypass {
		cfgPath := filepath.Join(installDir, ".env.config")
		if _, statErr := os.Stat(cfgPath); statErr == nil && signerPreflightRequired(installDir, detectedState) && !checkInstallSigners(installDir) {
			if nonInteractive {
				return installPreflightRefusal("No valid release signer is configured.\n" +
					"  The upgrader requires at least one trusted signer that can verify commit signatures.\n" +
					"  Run the installer interactively to approve a signer:\n" +
					"    " + diskpolicy.RerunCommand())
			}
			fmt.Println("No valid trusted signers configured. You must approve at least one signer before the install can proceed.")
			if err := runTrustSigners(installDir); err != nil {
				return err
			}
		}
	}

	stepLock := adoptedInstallLock
	if detectedState == install.StateFresh && adoptedUpgradeLock != nil {
		flag, err := upgrade.ReadFlagFile(installDir)
		if err != nil {
			return err
		}
		if flag != nil && flag.Holder == upgrade.HolderInstall && flag.Trigger == "install" {
			held, err := adoptedUpgradeLock.RevalidateRecoveryFlag(installDir, *flag)
			if err != nil {
				return err
			}
			if held.Trigger != "install" {
				return fmt.Errorf("inherited install marker changed trigger before continuation")
			}
			stepLock = adoptedUpgradeLock
			// Unlike a fresh shell-owned marker, recovery has OWN_FLAG unset.
			// The step-table continuation now owns the existing install cleanup.
			defer upgrade.ReleaseInstallFlag(stepLock)
		}
	}
	releaseFlag, err := acquireOrBypass(installDir, bypass, stepLock)
	if err != nil {
		return err
	}
	defer releaseFlag()

	// Check the two actual storage locations, not the caller's current directory.
	dockerRoot, rootErr := diskpolicy.DockerRoot(context.Background(), installDir)
	if rootErr != nil {
		return &installPreflightRefusalError{err: rootErr}
	}
	if err := diskpolicy.Check(installDir, dockerRoot, upgrade.SnapshotRoot(home)); err != nil {
		return &installPreflightRefusalError{err: err}
	}

	// --- Install-invocation / upgrade row lifecycle ---
	// Capability separation: install runs the step-table; the upgrader
	// owns public.upgrade (discovery + ledger).
	//
	// Log: one file per upgrade row in tmp/logs (ac9968). The install starts
	// tmp/logs/<time>-0-<ver>-<token>.log and links it to the row of the
	// checked-out commit once the database answers (linkInstallLogToRow);
	// the daemon / scheduled-upgrade path appends to the same row's log.
	// Install itself never authors an in_progress row under A20 capability
	// separation, so upgradeRowID stays 0 for the completion-defer path.
	var upgradeRowID int64

	// Create the run log so the admin UI can show what happened. Always create
	// for real installs (not bypass, not dev) — even for fresh installs where
	// the DB doesn't exist yet. Must be registered BEFORE the post-completion
	// defer so the pipe stays active during completion/supersede/retention
	// prints (defers are LIFO — this one drains last).
	var installLog *upgrade.ProgressLog
	var origStdout *os.File
	var pipeW *os.File
	var teeDone chan struct{}
	if !bypass && version != "dev" {
		// ac9968: the log starts with row id 0, since the database may not
		// answer yet; linkInstallLogToRow links it to the version's row as
		// soon as it does.
		installLog = upgrade.NewInstallLog(installDir, version, time.Now().UTC())
		// Tee stdout to the log file for the entire install duration.
		origStdout = os.Stdout
		pr, pw, pipeErr := os.Pipe()
		if pipeErr == nil {
			pipeW = pw
			os.Stdout = pw
			teeDone = make(chan struct{})
			go func() {
				defer close(teeDone)
				buf := make([]byte, 4096)
				for {
					n, readErr := pr.Read(buf)
					if n > 0 {
						// Best-effort tee: a write failure here means the
						// log file misses a chunk of console output, not a
						// failed install.
						_, _ = origStdout.Write(buf[:n])
						_, _ = installLog.File().Write(buf[:n])
					}
					if readErr != nil {
						break
					}
				}
			}()
		}
	}
	defer func() {
		if pipeW != nil {
			_ = pipeW.Close() // best-effort; unblocks the tee goroutine's Read below
			<-teeDone
			os.Stdout = origStdout
		}
		if installLog != nil {
			installLog.Close()
		}
	}()

	var upgradeDaemonFinalAction upgradeDaemonFinalAction
	var upgraderStoppedForInstall bool
	defer func() {
		if installErr != nil {
			if upgraderStoppedForInstall {
				fmt.Println(upgraderStoppedForInstallNotice(installDir))
			}
			return
		}
		if upgradeDaemonFinalAction == upgradeDaemonNoAction {
			return
		}
		if err := dispatchUpgradeDaemonFinalAction(installDir, upgradeDaemonFinalAction); err != nil {
			installErr = err
		}
	}()

	// STATBUS-382: the install holds the upgrade lock from here on, so the
	// upgrader is stopped before any step runs and started again only when
	// the install succeeds (stopUpgraderForInstall).
	upgraderStoppedByThisInstall = false
	if stopped, err := stopUpgraderForInstall(bypass); err != nil {
		return err
	} else if stopped {
		upgraderStoppedForInstall = true
		upgraderStoppedByThisInstall = true
		upgradeDaemonFinalAction = mergeUpgradeDaemonFinalAction(upgradeDaemonFinalAction, upgradeDaemonStart)
	}

	if !bypass && version != "dev" {
		defer func() {
			// Post-completion DB ops use pgx (parameter binding, no shell
			// escaping). The connection goes through Caddy's L4 proxy on
			// the loopback address — Caddy is guaranteed running because
			// the step-table's "Services" step completed before we get here.
			conn, connErr := connectInstallDB(installDir)
			if conn != nil {
				defer func() { _ = conn.Close(context.Background()) }()
			}

			// A3: POST_COMPLETION_DB_REACHABLE_AFTER_STEP_TABLE —
			// only fires when the primary install succeeded. If installErr is
			// already set we fall through to the cleanup branch; A10/A11 emit
			// log-only breadcrumbs if conn/UPDATE fail.
			if installErr == nil && connErr != nil {
				_, _ = fmt.Fprintf(installLog.File(),
					"INVARIANT POST_COMPLETION_DB_REACHABLE_AFTER_STEP_TABLE violated: pgx.Connect failed after healthy step-table: %v (install.go:%d, pid=%d)\n",
					connErr, thisLine(), os.Getpid())
				markTerminal(installDir, "POST_COMPLETION_DB_REACHABLE_AFTER_STEP_TABLE",
					fmt.Sprintf("pgx.Connect failed after healthy step-table: %v", connErr))
				installErr = fmt.Errorf("POST_COMPLETION_DB_REACHABLE_AFTER_STEP_TABLE: %w", connErr)
				return
			}

			if installErr == nil {
				// The link normally happened after Migrations; this covers a
				// run whose database first answered only now.
				linkInstallLogToRow(installDir, conn, version, installLog)
				logRelPath := ""
				if installLog != nil {
					logRelPath = installLog.RelPath()
				}
				if err := completeInstallUpgradeRow(installDir, conn, logRelPath, installLog.File()); err != nil {
					installErr = err
					return
				}
				// STATBUS-209 ARM A: clear box-wide read-only residue for the box's APP sessions
				// (which legitimately never self-exempt). Install has the DB up and, on this normal
				// completion, owns no upgrade — so a still-engaged window is STALE RESIDUE (e.g. a
				// crash between a rollback restore and its :7981 lift — the pair-terminal class).
				// Reuse the SAME ownership-gated backstop the daemon runs at boot: it self-guards
				// (no flag, no in_progress row, no restore-reattempt pending — the ABORT hold is
				// preserved) and clears loudly. Install's OWN completion write was already covered
				// by ARM B's session exemption; this is the box-wide clear for app writes. Best-
				// effort — a clear failure never fails a successful install.
				if svc := upgrade.NewService(installDir, false, version, commit); svc != nil {
					if lerr := svc.LoadConfigAndConnect(context.Background()); lerr == nil {
						svc.ClearStaleReadOnlyWindowIfUnowned(context.Background())
					}
					svc.Close()
				}
				// Notify the daemon so it picks up any newly available releases.
				// Best-effort: periodic discovery tick recovers on drop.
				if _, err := conn.Exec(context.Background(), "NOTIFY upgrade_check"); err != nil {
					log.Printf("Could not notify the upgrader after installation: %v. Its next scheduled check will retry.", err)
				}
				// Stamp install-invocation tracking in public.system_info.
				// Mirrors the support.go install_last_error* upsert pattern.
				// Best-effort: a failure here is a log-only breadcrumb — the
				// admin UI simply shows stale values until the next install.
				stampInstallInvocationTracking(conn, logRelPath, installDir)
				runInstallSupersede(conn, installDir)
				runInstallRetention(conn, upgradeRowID)
				runInstallCallback(installDir)
			}

		}()
	}

	// STATBUS-332 comparison point. Snapshot exactly what the generated
	// .env and Caddy config look like BEFORE this run can touch either —
	// "Credentials" below may ALSO regenerate both (it shells to
	// `sb config generate` when .env.credentials is missing), so this must
	// be taken here, before the step loop starts, never inside an
	// individual step. Architect's ruling (2026-08-31): the diff is over
	// the GENERATED .env, never .env.config — .env is where every declared
	// restart-class's key actually lands and the only thing a running
	// container ever reads.
	//
	// wasAlreadyRunning distinguishes a config REFRESH on a box already up
	// (checkServicesDone true here — "Services" below sees it, skips
	// `docker compose up`, so an explicit restart below is the ONLY way a
	// changed key ever reaches the running containers) from a fresh or
	// currently-down box ("Services" below runs `docker compose up -d`,
	// which starts every container against the freshly regenerated files
	// directly — restarting again immediately after would be pure noise,
	// and on a genuinely fresh box oldEnvSnapshot is empty, which would
	// otherwise misclassify every key as "changed" and restart nothing not
	// yet running anyway).
	oldEnvSnapshot, _ := os.ReadFile(filepath.Join(installDir, ".env"))
	missingCredentialKeysBeforeInstall = snapshotMissingDatabaseCredentials(installDir)
	if runInstallStepTableTestHook != nil {
		return runInstallStepTableTestHook()
	}
	// STATBUS-419 AC6: a file an uninstall kept in the operator's home moves
	// into the checkout before the Credentials or Administrator steps read
	// it, so exactly one copy exists while StatBus is installed.
	if err := adoptOperatorUserState(installDir); err != nil {
		return installPreflightRefusal(err.Error())
	}
	// STATBUS-419 AC10: backups an uninstall kept in ~/statbus.dbdumps move
	// back into the checkout's dbdumps folder, where ./sb db restore finds them.
	if err := adoptKeptBackups(installDir); err != nil {
		return installPreflightRefusal(err.Error())
	}
	oldCaddySnapshot := snapshotCaddyConfig(installDir)
	wasAlreadyRunning := checkServicesDone(installDir)
	var pendingRestarts map[config.RestartClass]bool

	steps := []step{
		{"Prerequisites", checkPrereqDone, runPrereq},
		{"Repository", checkRepoDone, runCloneRepo},
		{"Program", checkBinaryDone, runInstallBinary},
		{"Configuration", checkConfigDone, runCreateConfig},
		{"Credentials", checkCredsDone, runCreateCreds},
		// Directories owns ~/statbus-maintenance and ~/statbus-upgrade-snapshots. It must
		// not ride on Configuration's or Settings' done-checks (STATBUS-431):
		// those proxies (".env.config exists", "generated files match") can be
		// satisfied by other steps while the directories are never created, and
		// Docker then creates the bind-mount sources as root at compose up.
		{"Directories", checkDirectoriesDone, runEnsureDirectories},
		// "Trusted signers" writes UPGRADE_TRUSTED_SIGNER_* into .env.config,
		// but the upgrader reads the GENERATED .env. It therefore runs
		// BEFORE "Settings", the one step that generates .env, so the signer
		// is applied through the same path as every other .env.config key:
		// Settings renders it, Services/"Apply config changes" act on it
		// (RestartUpgradeDaemon is declared per signer key), and the daemon
		// started by "Upgrader" loads it. When it ran after Settings,
		// a fresh install printed "Added ... to .env.config" and then its
		// daemon reported no trusted signers (STATBUS-468). It needs only the
		// checkout (git verify-commit HEAD) and .env.config, both present here.
		//
		// Asking here puts the interactive signer prompt BEFORE the image
		// pull. That order is deliberate and accepted (STATBUS-468): the
		// operator answers every question up front and the long pull runs
		// unattended afterwards.
		{"Trusted signers", checkSignersDone, runTrustSignersStep},
		// "Certificate" installs an operator-supplied certificate
		// (STATBUS-429 AC4) through the SAME code path as
		// ./sb cert install (installCustomCertificate). It must run
		// after "Configuration" (.env.config exists, so the deployment
		// mode is known and TLS_CERT_FILE/TLS_KEY_FILE can be written)
		// and before "Settings", whose config generation renders the
		// Caddy templates referencing those paths and validates that
		// the files exist — and therefore long before "Services" first
		// starts the proxy. A fresh install is born serving the
		// supplied certificate. The prompt, like the signer prompt,
		// happens up front so the long image pull afterwards runs
		// unattended.
		{"Certificate", checkInstallCertDone, runInstallCertStep},
		{"Settings", checkEnvDone, runGenerateEnv},
		{"Images", checkImagesDone, runPullImages},
		{"Services", checkServicesDone, runStartServices},
		// "Apply config changes" is the ONLY step allowed to read the
		// comparison-point snapshots above — see
		// TestNoStepAfterApplyConfigChangesRegeneratesEnv (STATBUS-332's
		// required structural pin) for the guarantee that no step BELOW
		// this one regenerates .env again, which would silently invalidate
		// the diff this step already computed and applied.
		//
		// Positioned after "Services" (not immediately after "Generated
		// env"): wasAlreadyRunning must already be known, and on a
		// fresh/down box "Services" is itself what applies the new config
		// (docker compose up -d against files already on disk) — running
		// this step earlier would either restart containers that don't
		// exist yet or double up on `docker compose up`'s own work.
		{"Apply config changes", func(dir string) bool {
			if !wasAlreadyRunning {
				return true // "Services" above already (re)started everything against the new config
			}
			if settingsRestoredBeforeDetect {
				pendingRestarts = restartsAfterSettingsRestore()
				return false
			}
			newEnvSnapshot, err := os.ReadFile(filepath.Join(dir, ".env"))
			if err != nil {
				return false // let run() surface a clear error instead of silently skipping
			}
			changedKeys := diffEnvKeys(string(oldEnvSnapshot), string(newEnvSnapshot))
			newCaddySnapshot := snapshotCaddyConfig(dir)
			caddyChanged := newCaddySnapshot != oldCaddySnapshot
			if len(changedKeys) == 0 && !caddyChanged {
				return true // nothing changed — no restart needed (AC#2)
			}
			classesByKey, cerr := config.EnvKeyRestartClasses(dir)
			if cerr != nil {
				return false // let run() surface the real error
			}
			pendingRestarts = restartClassesForKeys(changedKeys, classesByKey)
			if caddyChanged {
				// TLS_CERT_FILE/TLS_KEY_FILE never reach the generated .env
				// at all (only these Caddy templates) — this is the second,
				// additive signal that closes that gap.
				pendingRestarts[config.RestartProxyRestart] = true
			}
			delete(pendingRestarts, config.RestartNone)
			return len(pendingRestarts) == 0
		}, func(dir string) error {
			return applyPendingRestarts(dir, pendingRestarts)
		}},
		// "Backup ownership" heals pre-upgrade-* dirs created by the
		// rsync alpine container before the chown-after-rsync fix
		// landed. Without this, ~/statbus-backups/ accumulates
		// indefinitely (statbus_<slot> can't traverse the 0700
		// messagebus-owned dirs → pruneBackups silently fails →
		// support-bundle archive step fails with "Permission denied").
		// Idempotent: no-op when all dirs are already deploy-user-owned.
		// Discovered during jo's v2026.05.4 recovery: 9 backup dirs
		// going back to March 2026 because none could be removed.
		{"Backup ownership", checkBackupOwnershipDone, healBackupOwnership},
		// "Database sessions" gates Seed + Migrations. Recovers from
		// Stage B of the rune.statbus.org wedge: prior systemd-killed
		// migrate-up loops leak postgres backends until max_connections
		// is exhausted, blocking subsequent migrate-up attempts. On a
		// healthy install this is a no-op: WHERE clause matches zero
		// rows, recheck passes immediately.
		{"Database sessions", checkSessionsClean, cleanOrphanSessions},
		{"Seed", checkSeedRestored, runSeedRestore},
		{"Migrations", checkMigrationsDone, runMigrations},
		{"JWT secret", checkJWTDone, runLoadJWT},
		{"Administrator", checkUsersDone, runCreateUsers},
		{"Upgrader", checkServiceDone, func(dir string) error {
			return runInstallService(dir, &upgradeDaemonFinalAction)
		}},
	}

	total := len(steps)
	allDone := true

	// R1 quiesce window: worker / app / rest must NOT be running across
	// the DDL phases (Seed + Migrations). The worker holds AccessShareLock
	// on statistical-history tables for the duration of each task; the
	// seed's DROP POLICY and migrations' CREATE/DROP INDEX need
	// AccessExclusiveLock on those same tables, and Postgres lock
	// manager parks the DDL indefinitely behind the worker's lock —
	// the wedge tcc had to manually break. compose.QuiesceClients stops
	// the running clients before we enter the DDL window. Restart exactly
	// the clients we stopped after the
	// window closes. db / proxy / caddy stay up throughout (db is the
	// DDL target; proxy + caddy serve maintenance views).
	//
	// We track quiesced state across the loop via a slice + bool pair
	// so the Resume call can fire exactly once even if Migrations was
	// already done (check passed) on the second invocation of install.
	var quiescedServices []string
	var quiesced bool
	resumeIfQuiesced := func() {
		if !quiesced {
			return
		}
		quiesced = false
		args := append([]string{"-d", "--no-build"}, quiescedServices...)
		resumeCmd, buildErr := compose.Up(context.Background(), installDir, args...)
		if buildErr == nil {
			resumeCmd.Stdout = os.Stdout
			resumeCmd.Stderr = os.Stderr
			buildErr = resumeCmd.Run()
		}
		if buildErr != nil {
			// Don't fail the install — DB is correct, the DDL window has
			// closed, and the operator can restart services manually if
			// the Resume itself errored. Surface as a clear warning so
			// it's not silent.
			fmt.Printf("  ⚠ Some services did not resume: %v\n", buildErr)
			fmt.Println("  Run the installer again to finish recovery:")
			fmt.Println("    " + diskpolicy.RerunCommand())
		}
		quiescedServices = nil
	}

	for i, s := range steps {
		prefix := fmt.Sprintf("[%d/%d] %-20s", i+1, total, s.name)

		if s.name == "Seed" {
			if err := holdBeforeSeedForTest(); err != nil {
				return err
			}
		}

		// Quiesce gate: enter the DDL window before Seed (only if we
		// actually need to run Seed; if check passes, skip quiesce and
		// stay outside the window). If a later step inside the window
		// (Migrations) succeeds, we exit on the way out. Names are
		// matched verbatim against the step slice above so renaming a
		// step here forces a deliberate revisit of this hook.
		if (s.name == "Seed" || s.name == "Migrations") && !quiesced && !s.check(installDir) {
			fmt.Printf("  Pausing application traffic before %s ...\n", s.name)
			stopped, err := compose.QuiesceClients(installDir)
			if err != nil {
				printInstallStepFailure(s.name, prefix, fmt.Errorf("quiesce clients: %w", err), i < total-1)
				return fmt.Errorf("quiesce clients before %s: %w (must not proceed with DDL on live services)", s.name, err)
			}
			if len(stopped) == 0 {
				fmt.Println("  Application traffic was already paused")
			} else {
				fmt.Println("  Application traffic paused; it will resume after database setup")
			}
			quiescedServices = stopped
			quiesced = true
		}

		alreadyDone, stepErr := executeInstallStep(s, installDir, func() {
			allDone = false
			fmt.Printf("%s RUNNING\n", prefix)
		})
		if alreadyDone {
			fmt.Printf("%s OK\n", prefix)
			if s.name == "Trusted signers" {
				if err := clearFirstInstallSignerPending(installDir); err != nil {
					return err
				}
			}
			if s.name == "Configuration" {
				if err := checkInstallPorts(installDir); err != nil {
					return &installPreflightRefusalError{err: err}
				}
			}
			// If we entered the quiesce window and Migrations was already
			// done (check passed on re-run after a prior partial install),
			// exit the window now — the DDL is fait accompli, services
			// can resume.
			if s.name == "Migrations" {
				resumeIfQuiesced()
				linkInstallLogWhenDatabaseAnswers(installDir, version, installLog)
			}
			continue
		}

		if stepErr != nil {
			line, fatal := stepRunOutcome(stepErr)
			if !fatal {
				// Non-fatal degrade (the Seed fast-path was lost or no seed
				// image existed): report honestly — NEVER "DONE" over a
				// swallowed restore error (STATBUS-018) — and proceed to the
				// next step (Migrations, still inside the quiesce window),
				// which does the real work.
				fmt.Printf("%s %s\n", prefix, line)
				continue
			}
			printInstallStepFailure(s.name, prefix, stepErr, i < total-1)
			// DO NOT auto-resume on failure: clients restarted on top of
			// a half-done DDL state could compound damage. The operator
			// re-runs ./sb install, which re-evaluates the quiesce window
			// from scratch (Migrations check fails → quiesce → run →
			// resume on success).
			return stepErr
		}

		fmt.Printf("%s DONE\n", prefix)
		if s.name == "Trusted signers" {
			if err := clearFirstInstallSignerPending(installDir); err != nil {
				return err
			}
		}
		if s.name == "Configuration" {
			if err := checkInstallPorts(installDir); err != nil {
				return &installPreflightRefusalError{err: err}
			}
		}

		// Resume gate: leave the DDL window after Migrations succeeds.
		// We don't resume after Seed (Migrations comes next inside the
		// window) but we ALSO don't resume early if Seed was the last
		// thing we ran and Migrations was already done — the check-
		// passes branch above handles that case.
		if s.name == "Migrations" {
			resumeIfQuiesced()
			linkInstallLogWhenDatabaseAnswers(installDir, version, installLog)
		}
	}

	// Belt-and-suspenders: if the loop somehow exits with the quiesce
	// flag still set (shouldn't happen — Migrations is always before
	// the loop tail), resume so the system isn't left with clients down.
	resumeIfQuiesced()

	// The config diff is computed at step 9, but the upgrader must not
	// restart until the install has finished Seed + Migrations. Its boot-migrate
	// writes up to DaemonSchemaFloor without owning the install flock.
	// Restart after the step table so the Upgrader step has also reconciled
	// the on-disk unit before the daemon loads the new binary and configuration.
	applyPendingUpgradeDaemonRestart(pendingRestarts, &upgradeDaemonFinalAction)

	// STATBUS-468: the signer the install approved must be the signer the
	// daemon loads. Checked before the completion banner can claim success,
	// and reported as the Trusted signers step's failure so the operator gets
	// the classified cause and remedy, not the generic stop line.
	if err := verifyTrustedSignersApplied(installDir); err != nil {
		prefix := "Trusted signers"
		for i, s := range steps {
			if s.name == "Trusted signers" {
				prefix = fmt.Sprintf("[%d/%d] %-20s", i+1, total, s.name)
			}
		}
		printInstallStepFailure("Trusted signers", prefix, err, true)
		return err
	}

	// Final check (audit B10): every service is running and the API answers
	// /ready. A step table that is all green over a restart-looping rest or a
	// proxy that never started must not print "Installation complete".
	fmt.Println()
	if err := verifyInstallServing(installDir, finalCheckBudget, finalCheckInterval); err != nil {
		return err
	}

	// STATBUS-394 AC5: the API answering /ready is not the site answering a
	// user. Fetch the advertised origins the way a user would (the chosen
	// name connected to this box, HTTPS verified when the certificate is
	// ours to verify). Plain HTTP and supplied-certificate failures stop the
	// install; an automatic ACME certificate that is not issued yet is
	// reported as "HTTPS is not working yet" and install completes.
	if _, err := verifyAdvertisedSite(installDir, visitCheckBudget, visitCheckInterval); err != nil {
		return err
	}

	fmt.Println()
	// STATBUS-464: the last word on every install is whether anyone can sign
	// in, loudly when nobody can or a supplied file's users are absent.
	reportInstallUsers(installDir)
	reportKeptBackups(installDir)
	if allDone {
		fmt.Println("All steps complete. Nothing to do.")
	} else {
		fmt.Println("Installation complete!")
		fmt.Println("=====================")
		for _, origin := range installVisitOrigins(installDir) {
			fmt.Printf("Visit: %s\n", origin)
		}
		fmt.Println("To check or repair this installation later, run:")
		fmt.Println("    " + diskpolicy.RerunCommand())
	}

	return nil
}

func printInstallStepFailure(stepName, prefix string, err error, rerun bool) {
	log.Printf("%s failed: %v", prefix, err)
	cause, fix := classifyInstallFailure(stepName, err)
	fmt.Printf("%s FAILED: This part of installation could not finish.\n", prefix)
	fmt.Println("INSTALL_CAUSE: " + cause)
	if fix != "" {
		fmt.Println("INSTALL_FIX: " + fix)
	}
	if rerun {
		fmt.Println("\nThen run the same install command again:")
		fmt.Println("    " + diskpolicy.RerunCommand())
	}
}

// ── Step checks (return true if step is already done) ──

func checkPrereqDone(_ string) bool {
	_, dockerErr := exec.LookPath("docker")
	_, gitErr := exec.LookPath("git")
	composeCmd, buildErr := compose.CommandContext(context.Background(), "", "version")
	if buildErr != nil {
		return false
	}
	composeErr := composeCmd.Run()
	return dockerErr == nil && gitErr == nil && composeErr == nil
}

func checkRepoDone(dir string) bool {
	gitDir := filepath.Join(dir, ".git")
	_, err := os.Stat(gitDir)
	return err == nil
}

func checkBinaryDone(dir string) bool {
	sb := filepath.Join(dir, "sb")
	info, err := os.Stat(sb)
	return err == nil && info.Mode().Perm()&0111 != 0
}

func checkConfigDone(dir string) bool {
	_, err := os.Stat(filepath.Join(dir, ".env.config"))
	return err == nil
}

func checkCredsDone(dir string) bool {
	_, err := os.Stat(filepath.Join(dir, ".env.credentials"))
	return err == nil
}

func checkEnvDone(dir string) bool {
	return config.GeneratedFilesMatch(dir)
}

func checkImagesDone(dir string) bool {
	servicesCmd, buildErr := compose.CommandContext(context.Background(), dir, "--profile", "all", "config", "--services")
	if buildErr != nil {
		return false
	}
	servicesOut, err := servicesCmd.Output()
	if err != nil {
		return false
	}
	imagesCmd, buildErr := compose.CommandContext(context.Background(), dir, "--profile", "all", "config", "--images")
	if buildErr != nil {
		return false
	}
	imagesOut, err := imagesCmd.Output()
	if err != nil {
		return false
	}
	images := strings.Fields(string(imagesOut))
	if len(images) != len(strings.Fields(string(servicesOut))) {
		return false
	}
	for _, image := range images {
		cmd, buildErr := compose.DockerCommandContext(context.Background(), dir, "image", "inspect", image)
		if buildErr != nil {
			return false
		}
		if err := cmd.Run(); err != nil {
			return false
		}
	}
	return true
}

func composeServicesHaveImages(servicesOutput string, imagesJSON []byte) bool {
	required := strings.Fields(servicesOutput)
	if len(required) == 0 {
		return false
	}
	type composeImage struct {
		ContainerName string `json:"ContainerName"`
		ID            string `json:"ID"`
	}
	var images []composeImage
	if err := json.Unmarshal(imagesJSON, &images); err != nil {
		return false
	}
	byService := make(map[string]string, len(images))
	for _, image := range images {
		containerName := strings.TrimSpace(image.ContainerName)
		for _, service := range required {
			if containerName == service || strings.HasSuffix(containerName, "-"+service) {
				byService[service] = strings.TrimSpace(image.ID)
			}
		}
	}
	for _, service := range required {
		if byService[service] == "" {
			return false
		}
	}
	return true
}

type dockerHealth uint8

const (
	dockerHealthAbsent dockerHealth = iota
	dockerHealthStarting
	dockerHealthHealthy
	dockerHealthUnhealthy
)

func classifyDockerHealth(raw string) (dockerHealth, error) {
	switch health := strings.TrimSpace(raw); health {
	case "":
		return dockerHealthAbsent, nil
	case "starting":
		return dockerHealthStarting, nil
	case "healthy":
		return dockerHealthHealthy, nil
	case "unhealthy":
		return dockerHealthUnhealthy, nil
	default:
		return dockerHealthAbsent, fmt.Errorf("unknown Docker health value %q (expected healthy, unhealthy, starting, or empty)", health)
	}
}

func (h dockerHealth) ready() bool { return h == dockerHealthHealthy }

func checkMigrationsDone(dir string) bool {
	// Done iff there are no pending migration files vs db.migration.
	// migrate.HasPending compares disk (migrations/*.up.sql) against the
	// applied versions table; single source of truth shared with `migrate up`.
	//
	// Historical note: this used to return true whenever MAX(version)>0 — i.e.
	// "any migration applied = all done" — which silently skipped newer
	// migrations on upgrade. That bug wedged five cloud servers on v2026.03.1.
	pending, err := migrate.HasPending(dir)
	if err != nil {
		// On error, fall through to runMigrations (it will surface the error
		// cleanly). "Done" would hide a real problem.
		return false
	}
	if pending {
		return false
	}
	// STATBUS-533: an extension-bump release may carry NO new migration
	// files — extension upgrades are the migrate runner's own lifecycle
	// step, not migrations. Drift (absent / older / newer vs the image
	// default) must therefore also route the box through runMigrations,
	// where migrate up reconciles or refuses loudly.
	drift, err := migrate.HasExtensionDrift(dir)
	if err != nil {
		return false
	}
	return !drift
}

func checkJWTDone(dir string) bool {
	desired, err := desiredJWTSecret(dir)
	if err != nil {
		return false
	}
	stored, err := readStoredJWTSecret(dir)
	return err == nil && jwtSecretsMatch(stored, desired)
}

func desiredJWTSecret(dir string) (string, error) {
	credentials, err := dotenv.Load(filepath.Join(dir, ".env.credentials"))
	if err != nil {
		return "", fmt.Errorf("load .env.credentials: %w", err)
	}
	secret, ok := credentials.Get("JWT_SECRET")
	if !ok || secret == "" {
		return "", fmt.Errorf("JWT_SECRET not found in .env.credentials")
	}
	return secret, nil
}

func jwtSecretsMatch(stored, desired string) bool {
	return desired != "" && stored == desired
}

var readStoredJWTSecret = func(dir string) (string, error) {
	psqlPath, prefix, env, err := migrate.PsqlCommand(dir)
	if err != nil {
		return "", err
	}
	args := append(prefix, "-t", "-A", "-c",
		"SELECT value FROM auth.secrets WHERE key = 'jwt_secret';")
	cmd, buildErr := migrate.Command(dir, psqlPath, args...)
	if buildErr != nil {
		return "", buildErr
	}
	cmd.Env = env
	out, err := cmd.Output()
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(out)), nil
}

// checkUsersDone: the Administrator step is done when someone can sign in,
// unless this run was given an explicit STATBUS_USERS_FILE whose entries do
// not all exist: an explicit file is the operator asking for those accounts,
// so its missing entries are created. A DETECTED file is applied only while
// nobody exists; on an established box it never silently resurrects an
// account an administrator deleted. Its absent users are reported loudly at
// the end instead (reportInstallUsers), with the command that adds them.
//
// Files are not even read on an established box without an explicit path: a
// later edit to one copy (home vs. installation) must never make the upgrade
// service's post-upgrade install fail. reportInstallUsers still warns about it.
func checkUsersDone(dir string) bool {
	count, err := countInstallUsers(dir)
	if err != nil || count == 0 {
		return false
	}
	if os.Getenv(installinput.UsersFile) == "" {
		return true
	}
	src, err := resolveUsersSource(dir)
	if err != nil {
		return false
	}
	missing, err := missingFileUsers(dir, src.users)
	return err == nil && len(missing) == 0
}

// userUnitPath returns the install destination for the user-level upgrader
// unit. The unit is copied here VERBATIM by writeUpgraderUnitFile (copyFile is
// a byte copy; the %h/%i/%u specifiers resolve at systemd runtime, not at copy
// time), so the on-disk file should be byte-identical to the repo template.
func userUnitPath() string {
	return unitfloor.UserUnitPath()
}

// unitFileMatchesRepo reports whether the on-disk user unit is byte-identical
// to the repo template (<dir>/ops/statbus-upgrader.service). Because the unit
// is installed verbatim, a byte-compare is the exact drift check: a drifted
// unit (e.g. rune's stale WatchdogUSec=infinity / TimeoutStartSec=90 vs the
// repo's 120/120) mismatches and must be reconciled. A missing on-disk unit
// (fresh box) also reports false so install writes it.
//
// STATBUS-308: the comparison itself now lives in internal/unitfloor, because
// the detection surfaces (upgrade verbs, the service's own tick) must ask the
// SAME question this install gate asks. Two implementations of "is this box's
// unit correct" would drift, and the one that drifts silently is the one that
// stops announcing — which is the exact failure this ticket exists to close.
//
// Delegates to FileMatchesRepo, NOT to Inspect: this must stay OS-independent.
// Inspect short-circuits to NotApplicable off Linux (so laptops are not alarmed),
// which would make this gate answer "matches" on macOS and silently disable the
// drift reconcile. unit_reconcile_test.go caught exactly that.
func unitFileMatchesRepo(dir string) bool {
	return unitfloor.FileMatchesRepo(dir)
}

func checkServiceDone(dir string) bool {
	// #4 unit-reconcile: a healthy (active) unit is NOT "done" if its on-disk
	// file has drifted from the repo template — otherwise a box that booted an
	// old unit keeps stale WatchdogSec/TimeoutStartSec forever (the rune
	// 90/infinity drift). Drift ⇒ not-done ⇒ runInstallService rewrites +
	// daemon-reload + restarts so the new timers actually arm.
	//
	// Delegated to unitfloor (STATBUS-308) so the install ladder and the
	// announce agree by construction. Semantics preserved exactly: non-Linux is
	// done, an underivable instance is NOT done (install should still try), and
	// anything short of file-correct-and-active is not done.
	r := unitfloor.Inspect(dir)
	return upgraderStepDone(r.State, upgraderStoppedByThisInstall)
}

// upgraderStepDone decides the Upgrader step's done-check from the unit's
// state (unitfloor) and whether this install stopped the upgrader itself.
func upgraderStepDone(state unitfloor.State, stoppedByThisInstall bool) bool {
	switch state {
	case unitfloor.NotApplicable:
		return true // Skip on non-Linux
	case unitfloor.OK:
		return true
	case unitfloor.Inactive:
		// STATBUS-382: this install stopped a correct, running unit itself
		// (stopUpgraderForInstall) and queued its start for install exit, so
		// the unit is as it should be; a box whose upgrader was not running
		// still runs the step and gets it started.
		return stoppedByThisInstall
	default:
		return false
	}
}

// upgraderStoppedByThisInstall records that runInstall stopped a running
// upgrader under the upgrade lock (stopUpgraderForInstall); checkServiceDone
// reads it so a quiet rerun reports the Upgrader step OK.
var upgraderStoppedByThisInstall bool

// serviceInstance returns the systemd instance name of the upgrader, e.g.
// "statbus-upgrader@statbus_dev.service" (cloud, user is statbus_<slot>) or
// "statbus-upgrader@statbus.service" (standalone, user is statbus).
// The instance suffix after `@` is the deployment user.
//
// STATBUS-527 renamed the unit from statbus-upgrade@. Code that must address
// whichever unit the box ACTUALLY runs during the transition goes through
// resolveUpgraderInstance (upgrader.go), never this formatter directly.
func serviceInstance(_ string) string {
	return unitfloor.InstanceName(os.Getenv("USER"))
}

// legacyServiceInstance returns the PRE-STATBUS-527 unit instance name. It
// exists for the migration code in upgrader.go (and the daemon's post-fixup
// handoff) — new unit operations must not use it.
func legacyServiceInstance(_ string) string {
	u := os.Getenv("USER")
	if u == "" {
		return ""
	}
	return fmt.Sprintf("%s@%s.service", legacyUpgraderUnitBase, u)
}

// ── Step runners ──

func runPrereq(_ string) error {
	return checkPrerequisites()
}

func runCloneRepo(dir string) error {
	if err := runCmd("git", "clone", "--depth", "1",
		"https://github.com/statisticsnorway/statbus.git", dir); err != nil {
		return err
	}
	// Canonicalize product-owned git configuration after cloning.
	normalizeGitRemote(dir)
	return nil
}

// normalizeGitRemote rewrites product-owned remote configuration to its
// canonical form. Deploy-branch refspecs are deliberately never added: after
// STATBUS-248 retired that transport, a stale explicit refspec makes every fetch
// fail as soon as its remote branch is deleted.
func normalizeGitRemote(dir string) {
	// STATBUS-325: remote.origin.fetch is product-owned derived config —
	// rewritten to canonical here on every install, exactly as .env is
	// regenerated rather than patched. This replaces the old stale-entry
	// remover, which used `git config --unset` and therefore REFUSED whenever
	// multiple values matched: against the triplicated db-seed state it was
	// aimed at, it could not clean anything at all.
	//
	// No mutex needed at THIS call site: runCloneRepo runs inside the step
	// table, which executes after acquireOrBypass — this process already holds
	// the upgrade mutex. The apply-latest call site has no such protection and
	// takes the lock itself (STATBUS-323).
	if err := upgrade.NormalizeRefspecs(dir); err != nil {
		log.Printf("normalize remote.origin.fetch: %v (continuing; a later fetch will report accurately if the refspec is unusable)", err)
	}

	// STATBUS-324: same treatment for the remote URL itself. Boxes born before
	// the HTTPS convention carry SSH-era origins, which need a key the box may
	// not have — for a repository that is public and needs none. Repaired here,
	// beside the refspec, because both are the same kind of thing: derived config
	// the product owns and rewrites on every install.
	if err := upgrade.NormalizeOriginURL(dir); err != nil {
		log.Printf("normalize remote.origin.url: %v (continuing; a later fetch will report accurately if the remote is unreachable)", err)
	}

}

func runInstallBinary(dir string) error {
	sbDst := filepath.Join(dir, "sb")
	sbSrc, err := os.Executable()
	if err != nil {
		return fmt.Errorf("find current binary: %w", err)
	}
	// Don't copy if we're already running from the install dir
	if sbSrc == sbDst {
		return nil
	}
	if err := copyFile(sbSrc, sbDst); err != nil {
		return fmt.Errorf("copy binary: %w", err)
	}
	return os.Chmod(sbDst, 0755)
}

func validateFreshInstallInput(dir string, bypass bool) error {
	if bypass {
		return nil
	}
	configPath := os.Getenv(installinput.EnvConfig)
	configDone := checkConfigDone(dir)
	if configDone {
		return nil
	}
	if !nonInteractive && configPath == "" && !stdinIsTerminal() {
		return stdinNotTerminalError{}
	}
	if nonInteractive || configPath != "" {
		answers, err := installinput.ReadAnswers(configPath, trustGitHubUser)
		if err != nil {
			return err
		}
		trustGitHubUser = answers.Trust
	}
	if configPath != "" && trustGitHubUser == "" {
		return installinput.MissingTrustInConfig(configPath)
	}
	// STATBUS-464: the users input is resolved before anything is changed. A
	// supplied file that is unreadable, empty or contradicted refuses here, and
	// an unattended run with no users file refuses instead of finishing with
	// nobody able to sign in.
	return validateUsersInput(dir)
}

func importPendingSignerConsent(dir string) error {
	configPath := os.Getenv(installinput.EnvConfig)
	if configPath == "" {
		return nil
	}
	answers, err := installinput.ReadAnswers(configPath, trustGitHubUser)
	if err != nil {
		return err
	}
	trustGitHubUser = answers.Trust
	return nil
}

func clearFirstInstallSignerPending(dir string) error {
	if err := os.Remove(filepath.Join(dir, firstInstallSignerPending)); err != nil && !os.IsNotExist(err) {
		return fmt.Errorf("clear first-install signer state: %w", err)
	}
	return nil
}

func runCreateConfig(dir string) error {
	var content string
	var err error
	if nonInteractive || os.Getenv(installinput.EnvConfig) != "" {
		content, err = installinput.Read(os.Getenv(installinput.EnvConfig))
		if err == nil {
			answers := dotenv.FromString(content)
			mode, _ := answers.Get("CADDY_DEPLOYMENT_MODE")
			domain, _ := answers.Get("SITE_DOMAIN")
			if mode == "standalone" {
				showInstallDomainAdvice(domain)
			}
			// STATBUS-466: the same non-blocking country-code warning the
			// interactive question gives; a deliberate test code proceeds.
			name, _ := answers.Get("DEPLOYMENT_SLOT_NAME")
			code, _ := answers.Get("DEPLOYMENT_SLOT_CODE")
			if advice := installinput.AnswerAdvice(mode, name, code); advice != "" {
				fmt.Println("  " + advice)
			}
		}
	} else {
		fmt.Println()
		// One typo used to be permanent: the answers went straight to
		// .env.config. They are shown for acceptance first, and rejecting the
		// review asks every question again with the previous answers as the
		// defaults, so only the wrong one needs retyping. Nothing is written
		// before acceptance.
		previous := map[string]string{}
		for {
			mode := ""
			// The suggested mode is installinput.SuggestedMode for every host;
			// no hardware or checkout signal is consulted (STATBUS-465).
			content, err = installinput.Validate(installinput.Ask(func(label, fallback string) string {
				answer := questionnairePrompt(label, fallback)
				if strings.HasSuffix(label, "Domain name") {
					for attempts := 0; answer == "" && attempts < 3; attempts++ {
						fmt.Println("  Please enter the web address people will use. For local testing, use local.statbus.org.")
						answer = questionnairePrompt(label, fallback)
					}
				}
				if strings.HasSuffix(label, "Deployment mode (development/standalone/private)") {
					mode = answer
				}
				if strings.HasSuffix(label, "Domain name") && mode == "standalone" && answer != "" {
					showInstallDomainAdvice(answer)
				}
				return answer
			}, previous))
			if err != nil || confirmQuestionnaireAnswersFn(content) {
				break
			}
			previous = installinput.AnswerValues(content)
		}
	}
	if err != nil {
		return err
	}
	// STATBUS-464 REVERSES the earlier rule that the users file was "explicit
	// and optional, never discovered by a hidden home-directory name". That rule
	// let the Finland install finish with the operator's file never read and no
	// account able to sign in. The installer now also DETECTS and announces the
	// visible operator-home input ~/statbus.users.yml (STATBUS-437's documented
	// convention, not a hidden name); STATBUS_USERS_FILE still wins over it.
	// The chosen file is copied into the installation as .users.yml here; the
	// Administrator step announces it and creates its users.
	usersSrc, err := resolveUsersSource(dir)
	if err != nil {
		return err
	}
	if err := importUsersSourceIntoProject(dir, usersSrc); err != nil {
		return err
	}
	// Slot spacing is an NSO default, not a questionnaire input.
	content += "DEPLOYMENT_SLOT_PORT_OFFSET=1\n" + diskpolicy.PolicyConfig
	// Write provenance before config: a port refusal follows configuration
	// immediately, long before the trusted-signers step. Never create this
	// marker when repairing an existing configuration.
	if err := os.WriteFile(filepath.Join(dir, firstInstallSignerPending), []byte("pending\n"), 0600); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, ".env.config"), []byte(content), 0600)
}

func runCreateCreds(dir string) error {
	return generateInstallerConfig(dir)
}

// A generated .env identifies a previous installation pass, whose secrets
// may predate the credential split: they are moved by config.MigrateSecrets,
// the same function ./sb config migrate runs. A newly authored secret on a
// fresh install must be refused rather than silently relocated.
func generateInstallerConfig(dir string) error {
	_, err := os.Stat(filepath.Join(dir, ".env"))
	if err == nil {
		if _, err := config.MigrateSecrets(dir); err != nil {
			return err
		}
		return config.GenerateInDir(dir, false)
	}
	if !os.IsNotExist(err) {
		return fmt.Errorf("stat generated config: %w", err)
	}
	return config.GenerateInDir(dir, false)
}

func runGenerateEnv(dir string) error {
	// Migrate .env.config paths from devops/ → ops/ (one-time, idempotent)
	migrateConfigPaths(dir)

	if err := generateInstallerConfig(dir); err != nil {
		return err
	}
	// Now that config exists, normalize the product-owned fetch configuration.
	normalizeGitRemote(dir)
	// Directory creation is NOT this step's side effect (STATBUS-431): it lives
	// in the Directories step, whose outcome-based check cannot be satisfied by
	// this step's generated files.
	return nil
}

func runPullImages(dir string) error {
	// Try pull first (pre-built from ghcr.io)
	if err := runCmdDir(dir, "docker", "compose", "--profile", "all", "pull"); err != nil {
		// The binary's build identity decides (doc/sb-build-identity.md): a
		// release install runs only the published images; a source build may
		// fall back to building what the registry does not have.
		if isReleaseBuild() {
			return fmt.Errorf("image pull failure: %w", err)
		}
		// Fall back to build for services without pre-built images
		fmt.Println("  Pull incomplete, building remaining images locally...")
		if buildErr := runCmdDir(dir, "docker", "compose", "--profile", "all", "build"); buildErr != nil {
			return fmt.Errorf("image pull failure and local build failure: %w", buildErr)
		}
		return nil
	}
	return nil
}

// diffEnvKeys returns every key whose value differs between oldContent and
// newContent — added, removed, or changed — STATBUS-332's DETECT-WHAT-CHANGED
// step. Diffing is over the GENERATED .env content itself, never
// .env.config (architect's ruling, 2026-08-31): .env is where every
// declared restart-class's key actually lands, and the only thing a running
// container ever reads.
func diffEnvKeys(oldContent, newContent string) []string {
	oldKV := dotenv.FromString(oldContent).Parse()
	newKV := dotenv.FromString(newContent).Parse()
	seen := make(map[string]bool, len(oldKV)+len(newKV))
	var changed []string
	for k, v := range newKV {
		seen[k] = true
		if ov, ok := oldKV[k]; !ok || ov != v {
			changed = append(changed, k)
		}
	}
	for k := range oldKV {
		if seen[k] {
			continue
		}
		changed = append(changed, k) // present before, absent now
	}
	return changed
}

// snapshotCaddyConfig concatenates the content of every file
// config.CaddyConfigFiles names (each tagged with its own name, so a
// same-length swap between two files can't cancel out), so two snapshots
// compare equal iff none of those files' content differs. This is the
// second, additive restart signal STATBUS-332 needs: TLS_CERT_FILE and
// TLS_KEY_FILE are .env.config keys that NEVER reach the generated .env at
// all — they only ever reach these Caddy templates — so a .env-only diff
// cannot see a cert-path change. A missing file is a legitimate observation
// (it reads as "") — a FAILED read is not, and must never be silently
// folded into "".
//
// A genuine read error (permission, I/O — anything but "does not exist") is
// NOT evidence the file is unchanged; it is evidence we could not tell.
// Swallowing it (the original `data, _ := os.ReadFile(...)`) meant a file
// unreadable in BOTH the old and new snapshot compared equal — including
// for a PERSISTENT cause (e.g. permission bits that never change across the
// whole install run), where even naming the error in the string would still
// compare equal to itself. So a read error is folded in with a per-call
// nonce, guaranteeing it can never spuriously match any other snapshot,
// including a repeat of the identical failure. Erring toward an
// unnecessary restart is the safe direction; erring toward a silently
// unapplied Caddy config change is not (architect's ruling, 2026-08-31).
func snapshotCaddyConfig(dir string) string {
	var b strings.Builder
	for _, name := range config.CaddyConfigFiles {
		data, err := os.ReadFile(filepath.Join(dir, "caddy", "config", name))
		fmt.Fprintf(&b, "\x00%s\x00", name)
		switch {
		case err == nil:
			b.Write(data)
		case os.IsNotExist(err):
			// Legitimate absence, not a failure to observe — stays "".
		default:
			fmt.Fprintf(&b, "\x00READ-ERROR:%v:%d\x00", err, time.Now().UnixNano())
		}
	}
	return b.String()
}

// restartClassesForKeys unions the declared restart classes of every changed
// key into ONE set. Several real generated keys are consumed by more than
// one service simultaneously (DEBUG, DEPLOYMENT_SLOT_CODE, JWT_SECRET), so
// this must be a set, never a scalar (architect's ruling, 2026-08-31). A key
// absent from classesByKey should be unreachable in production — the
// completeness test in internal/config (TestGenerateEnvContent_EveryKeyHasARestartClass)
// guarantees every key generateEnvContent writes carries a declaration — so
// this simply contributes nothing for such a key rather than crashing an
// operator's install over a gap that test already closes off.
func restartClassesForKeys(keys []string, classesByKey map[string][]config.RestartClass) map[config.RestartClass]bool {
	result := map[config.RestartClass]bool{}
	for _, k := range keys {
		for _, c := range classesByKey[k] {
			result[c] = true
		}
	}
	return result
}

// composeApplyService recreates the actual `docker compose up -d --no-deps
// <service>` service so changed .env interpolation is actually injected —
// restart reuses creation-time config, proven 2026-09-01. It is held as a
// package-level seam — the same pattern release_coverage_authority.go's
// scenarioEvidence already uses — so a test can substitute a fake and
// assert EXACTLY which services are recreated (AC#1: per-class, isolated)
// and that NONE are when nothing changed (AC#2), without a live docker
// daemon. Production never reassigns it.
func composeApplyServiceDefault(dir, service string) error {
	cmd, err := compose.Up(context.Background(), dir, "-d", "--no-deps", service)
	if err != nil {
		return err
	}
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

var composeApplyService = composeApplyServiceDefault

// composeRestartService restarts a running service so it rereads files it
// loads at start, such as Caddy's /etc/caddy, the same command cert.go uses
// after placing a certificate. A seam like composeApplyService.
var composeRestartService = func(dir, service string) error {
	cmd, err := compose.CommandContext(context.Background(), dir, "restart", service)
	if err != nil {
		return err
	}
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

// applyPendingRestarts applies only compose classes at step 9. The daemon is
// deferred to after the step table because its boot-migrate is a DDL writer.
// Order among compose services remains db first, then rest/worker/app/proxy.
func applyPendingRestarts(dir string, pending map[config.RestartClass]bool) error {
	type action struct {
		class   config.RestartClass
		service string
	}
	order := []action{
		{config.RestartDB, "db"},
		{config.RestartRest, "rest"},
		{config.RestartWorker, "worker"},
		{config.RestartApp, "app"},
		{config.RestartProxyRestart, "proxy"},
	}
	restarted := false
	for _, a := range order {
		if !pending[a.class] {
			continue
		}
		restarted = true
		fmt.Printf("  Applying config change to %s (recreate)...\n", a.service)
		if err := composeApplyService(dir, a.service); err != nil {
			return fmt.Errorf("docker compose up -d --no-deps %s: %w", a.service, err)
		}
		// The proxy class is "Caddy must restart" (config.RestartProxyRestart).
		// `up -d` only replaces the container when its compose definition
		// changed; a change to caddy/config/*.caddyfile alone (a custom
		// certificate) leaves it running with the old config, so restart it.
		if a.class == config.RestartProxyRestart {
			if err := composeRestartService(dir, a.service); err != nil {
				return fmt.Errorf("docker compose restart %s: %w", a.service, err)
			}
		}
	}
	if pending[config.RestartUpgradeDaemon] {
		restarted = true
		fmt.Println("  Upgrader restart deferred until after Migrations and unit reconciliation.")
	}
	if !restarted {
		fmt.Println("  No config changes require applying.")
	}
	return nil
}

// applyPendingUpgradeDaemonRestart performs the step-9 decision only after the
// install's DDL window closes and the Upgrader step has reconciled the
// unit. The helper only coalesces the final action; lifecycle dispatch remains
// deferred until after serving verification and completion mutations.
func applyPendingUpgradeDaemonRestart(pending map[config.RestartClass]bool, action *upgradeDaemonFinalAction) {
	// This install may be the active daemon's post-upgrade child. The parent
	// exits 42 after the child returns so systemd performs the one safe handoff.
	// Queuing a restart here would duplicate that parent handoff.
	if pending[config.RestartUpgradeDaemon] && !postUpgradeFixup && os.Getenv("STATBUS_POST_UPGRADE_FIXUP") != "1" {
		*action = mergeUpgradeDaemonFinalAction(*action, upgradeDaemonRestart)
	}
}

// checkSessionsClean returns true iff there are no detectable ZOMBIES
// requiring cleanup. Two zombie classes:
//   - Empty-application_name advisory-lock holders (pre-rc.07 zombies
//     from a killed migrate.Up before Fix 6a tagged its sessions, OR
//     unknown external clients holding session-level locks)
//   - Backends > 5 minutes old running TRUNCATE/INSERT/CALL on
//     statistical_* tables (subprocess zombies from a killed migrate.Up's
//     psql children)
//
// Pool saturation alone is NOT a zombie signal. PostgREST + worker + app
// generate legitimate connection bursts that exceed any reasonable
// "% of max_connections" threshold during normal operation —
// worker.process_tasks alone can spike connections during queue draining.
// Earlier versions of this function flagged saturation as unhealthy, which
// caused cleanOrphanSessions's recheck-after-cleanup to falsely fail on
// healthy busy systems (observed on rune post-recovery; the rc.07/08/09
// install-fixups all failed at step 9 not because cleanup didn't work
// but because the worker was momentarily busy when the recheck SQL ran).
//
// If you genuinely have max_clients exhausted with no zombies visible,
// the system is just overloaded — that's a different problem with a
// different remedy (raise max_connections, reduce client count). Not
// something cleanOrphanSessions can fix.
//
// The GATE itself is now PID-liveness-aware (STATBUS-055): it shares the
// zombieAdvisoryHolders detection with cleanOrphanSessions Phase 2, so a dead-PID
// statbus-migrate-<PID> advisory holder TRIGGERS cleanup. Previously the gate's
// SQL counted only EMPTY-application_name advisory holders and missed the tagged
// dead-PID holder; because Phase 2 runs ONLY when this gate returns false, that
// blindness meant the cleanup never ran and the next migrate stalled on the held
// lock (a bounded multi-minute recovery delay). The gate and the action now use
// one detection, so they can never diverge again.
// installerManagedHomeDirs are the directories the installation itself must
// own under the install user's home: the upgrade snapshot folder
// (upgrade.SnapshotRootName), service state that Docker would otherwise
// create as ROOT at compose up (STATBUS-431). The maintenance folder lives in
// the checkout (maintenance.Dir) and the Directories step ensures it too.
var installerManagedHomeDirs = []string{upgrade.SnapshotRootName}

// checkDirectoriesDone is outcome-based on purpose (STATBUS-431): true iff
// every managed home directory exists, is a directory, is owned by the
// install user, and passes a real write probe. It never consults proxy
// artifacts (.env.config/.env presence), so no other step's side effects can
// mark this one done. A pre-rename ~/statbus-backups that may move now
// (STATBUS-574) also leaves the step to do.
func checkDirectoriesDone(dir string) bool {
	home, err := os.UserHomeDir()
	if err != nil {
		return false
	}
	if upgrade.SnapshotRootMovePending(home) {
		if allowed, _ := upgrade.SnapshotRootMoveAllowed(dir); allowed {
			return false
		}
	}
	for _, name := range installerManagedHomeDirs {
		dir := filepath.Join(home, name)
		info, err := os.Stat(dir)
		if err != nil || !info.IsDir() {
			return false
		}
		if stat, ok := info.Sys().(*syscall.Stat_t); ok && stat.Uid != uint32(os.Getuid()) {
			return false
		}
		if !hostrepair.Writable(dir) {
			return false
		}
	}
	if !hostrepair.Writable(maintenance.LogsDir(dir)) || maintenance.OldPathsPresent(dir) {
		return false
	}
	return true
}

// runEnsureDirectories creates (or repairs) the managed home directories as
// the install user. A root-owned or unwritable one is repaired through the
// shared container mechanism (hostrepair, the STATBUS-429 pattern) without
// sudo. Failures are fatal to the step — never log.Printf-and-continue,
// which is how the swallowed runGenerateEnv mkdirs hid this class for a week.
//
// It first carries a pre-rename ~/statbus-backups to the upgrade snapshot
// folder (upgrade.MigrateSnapshotRoot) unless the upgrade marker records an
// upgrade: that upgrade's recovery restores the snapshot where it was
// recorded, and the upgrader finishes the move once the marker is gone.
func runEnsureDirectories(dir string) error {
	home, err := os.UserHomeDir()
	if err != nil {
		return fmt.Errorf("cannot determine home directory (HOME unset?): %w", err)
	}
	if !upgrade.SnapshotRootMovePending(home) {
		// Nothing to carry over.
	} else if allowed, why := upgrade.SnapshotRootMoveAllowed(dir); allowed {
		move, err := upgrade.MigrateSnapshotRoot(home)
		for _, line := range move.Lines(home) {
			fmt.Println(line)
		}
		if err != nil {
			return fmt.Errorf("directories step: %w", err)
		}
	} else {
		fmt.Printf("  Keeping ~/%s in place for now: %s. The upgrader moves it to ~/%s when that upgrade is finished.\n",
			upgrade.LegacySnapshotRootName, why, upgrade.SnapshotRootName)
	}
	for _, name := range installerManagedHomeDirs {
		if err := hostrepair.EnsureWritable(dir, filepath.Join(home, name)); err != nil {
			return fmt.Errorf("directories step: %s: %w", name, err)
		}
	}
	if err := hostrepair.EnsureWritable(dir, maintenance.LogsDir(dir)); err != nil {
		return fmt.Errorf("directories step: %s: %w", maintenance.Dir(dir), err)
	}
	// The paths earlier releases used for Caddy go once no upgrade is
	// recorded: an upgrade in progress may still have the earlier Caddy
	// reading them (see maintenance.MoveIntoFolder). The post-upgrade fixup
	// runs after the upgrade removed its marker, so the introducing upgrade
	// ends here with only the folder.
	if allowed, why := upgrade.SnapshotRootMoveAllowed(dir); allowed {
		if err := maintenance.RetireOldPaths(dir); err != nil {
			return fmt.Errorf("directories step: %w", err)
		}
	} else {
		fmt.Printf("  Keeping the earlier paths for Caddy for now: %s.\n", why)
	}
	return nil
}

// checkBackupOwnershipDone returns true iff every pre-upgrade-* dir
// in the upgrade snapshot folder is owned by the deploy user. False (need to
// heal) iff at least one is owned by someone else — typically the
// in-container postgres user (uid 70 on alpine-postgres, uid 101
// on debian-postgres) leaking through the rsync container's bind
// mount as messagebus / arbitrary system user on the host.
//
// No backups present → trivially "done" (nothing to heal).
// HOME unreadable → trivially "done" (caller can't recover further).
func checkBackupOwnershipDone(_ string) bool {
	home, err := os.UserHomeDir()
	if err != nil {
		return true
	}
	root := upgrade.SnapshotRoot(home)
	entries, err := os.ReadDir(root)
	if err != nil {
		// Backup root doesn't exist yet → nothing to heal.
		return true
	}
	deployUID := uint32(os.Getuid())
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		name := e.Name()
		if !strings.HasPrefix(name, "pre-upgrade-") {
			continue
		}
		info, err := os.Stat(filepath.Join(root, name))
		if err != nil {
			continue // skip unreadable entries; subsequent runs catch them
		}
		stat, ok := info.Sys().(*syscall.Stat_t)
		if !ok {
			continue // non-POSIX platform; can't probe ownership
		}
		if stat.Uid != deployUID {
			return false // at least one dir needs healing
		}
	}
	return true
}

// healBackupOwnership chowns every pre-upgrade-* dir under
// the upgrade snapshot folder to the deploy user via a single alpine container.
// The container runs as root and can change ownership; the host-side
// process (statbus_<slot>) cannot, because the dirs are currently
// owned by the in-container postgres user that leaked through the
// rsync bind mount during backup creation.
//
// chmod -R u=rwX,go=rX yields 0755 on dirs / 0644 on files — making
// them traversable (pruneBackups can remove them) and readable
// (support-bundle archive step can tar them) while keeping write
// restricted to the deploy user.
//
// Idempotent: re-running on already-deploy-user-owned dirs is a no-op
// (chown to the same uid is a metadata-only operation; chmod to the
// same mode is also a no-op).
func healBackupOwnership(_ string) error {
	home, err := os.UserHomeDir()
	if err != nil {
		return fmt.Errorf("cannot determine home directory (HOME unset?): %w", err)
	}
	root := upgrade.SnapshotRoot(home)
	if _, err := os.Stat(root); err != nil {
		// Nothing to heal — backup root missing or unreadable.
		return nil
	}
	deployUID := os.Getuid()
	deployGID := os.Getgid()
	// One alpine container, one find invocation, all pre-upgrade-* dirs
	// at once. The `-mindepth 1 -maxdepth 1` keeps the chown contained
	// to top-level entries (we recurse via -R below, separately, to keep
	// the find expression tractable).
	shellCmd := fmt.Sprintf(
		"find /backup -mindepth 1 -maxdepth 1 -name 'pre-upgrade-*' -type d "+
			"-exec chown -R %d:%d {} + -exec chmod -R u=rwX,go=rX {} +",
		deployUID, deployGID,
	)
	cmd, buildErr := compose.DockerCommandContext(context.Background(), "", "run", "--rm",
		"-v", root+":/backup",
		"alpine", "sh", "-c", shellCmd,
	)
	if buildErr != nil {
		return fmt.Errorf("construct docker ownership repair: %w", buildErr)
	}
	out, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("docker chown of %s failed: %w\n%s", root, err, out)
	}
	return nil
}

// ── STATBUS-055: shared zombie-advisory-holder detection ─────────────────────
//
// The migrate advisory lock (pg_advisory_lock(hashtext('migrate_up'))) is held
// by a Go connection tagged `statbus-migrate-<pid>` (migrate.acquireAdvisoryLock,
// migrate.go). When that migrate process dies (OOM / SIGKILL / reboot) but its
// connection lingers (a proxy absorbs the socket close until TCP keepalive reaps
// it), the server still shows a GRANTED advisory lock held by a dead-PID-tagged
// backend. Pure SQL cannot tell dead from live — only a host-side
// syscall.Kill(pid, 0) can. This detection is SHARED by the gate
// (checkSessionsClean — decide whether to clean) and the action
// (cleanOrphanSessions Phase 2 — the kill), so the gate can never again be blind
// to what the action can reclaim (the STATBUS-055 gap).
//
// syscall.Kill is meaningful ONLY on the host where migrate's PID lived; every
// caller runs inside `./sb install` on that host (all checkSessionsClean callers
// + cleanOrphanSessions).

// zombieHolder is an advisory-lock holder whose lock should be reclaimed.
type zombieHolder struct {
	BackendPID int
	AppName    string
	Reason     string
}

// procAlive reports whether pid is a live process. Any syscall.Kill error (ESRCH
// = dead; also EPERM) is treated as not-live — matching the prior inline Phase-2
// behaviour; safe because migrate runs as the same user as install, so EPERM does
// not arise for our own migrate PIDs.
func procAlive(pid int) bool { return syscall.Kill(pid, 0) == nil }

// classifyAdvisoryHolder decides whether an advisory-lock holder with the given
// application_name is a zombie whose lock should be reclaimed. Pure (the PID
// liveness probe is injected), so it is Docker-free unit-tested:
//   - ""                                     → zombie (unidentified — see below).
//   - "statbus-migrate-<pid>" dead           → zombie.
//   - "statbus-migrate-<pid>" alive          → legitimate (a healthy migration
//     idling between statements); leave alone.
//   - "statbus-upgrade-daemon-<pid>" dead    → zombie (STATBUS-149).
//   - "statbus-upgrade-daemon-<pid>" alive   → legitimate (the running
//     upgrader's own lock connection); leave alone.
//
// The application_name token kept the pre-STATBUS-527 name ON PURPOSE: it is a
// wire token written by every already-running daemon, and orphan
// classification must keep matching daemons started by pre-rename binaries.
//   - malformed tag (Atoi fails, e.g. the "statbus-migrate-sql-<pid>" SUBPROCESS
//     tag) or any other app_name (worker / psql / PostgREST pool) → leave alone.
//
// KNOWN STATBUS advisory-lock tags on the app DB (all our clients now tag
// themselves): 'statbus-migrate-<pid>' (migrate.go:833) and
// 'statbus-upgrade-daemon-<pid>' (service.go recoveryDSN). (migrate SUBPROCESS
// psql tags 'statbus-migrate-sql-<pid>' but does not hold this lock;
// 'statbus-seed-*' from AcquireSeedLock connects to dbname=postgres and is
// filtered out by zombieAdvisoryHolders' a.datname = current_database().) With
// every client tagged, an EMPTY application_name on our DB is genuinely
// unidentified → kill it; a future untagged client is diagnosable by diffing an
// observed tag against this list.
func classifyAdvisoryHolder(appName string, pidAlive func(int) bool) (zombie bool, reason string) {
	switch {
	case appName == "":
		return true, "empty application_name → unidentified zombie"
	case strings.HasPrefix(appName, "statbus-migrate-"):
		ownerStr := strings.TrimPrefix(appName, "statbus-migrate-")
		ownerPID, err := strconv.Atoi(ownerStr)
		if err != nil {
			return false, fmt.Sprintf("malformed migrate tag %q → leaving alone", appName)
		}
		if !pidAlive(ownerPID) {
			return true, fmt.Sprintf("owner PID %d is dead → zombie", ownerPID)
		}
		return false, fmt.Sprintf("owner PID %d is alive → legitimate", ownerPID)
	case strings.HasPrefix(appName, "statbus-upgrade-daemon-"):
		ownerStr := strings.TrimPrefix(appName, "statbus-upgrade-daemon-")
		ownerPID, err := strconv.Atoi(ownerStr)
		if err != nil {
			return false, fmt.Sprintf("malformed upgrade-daemon tag %q → leaving alone", appName)
		}
		if !pidAlive(ownerPID) {
			return true, fmt.Sprintf("upgrade-daemon owner PID %d is dead → zombie", ownerPID)
		}
		return false, fmt.Sprintf("upgrade-daemon owner PID %d is alive → legitimate", ownerPID)
	default:
		return false, fmt.Sprintf("non-statbus-managed application_name %q → legitimate", appName)
	}
}

// zombieAdvisoryHolders queries every advisory-lock holder in the app DB and
// returns those classified as zombies (empty-app or dead-PID-tagged). Uses the
// pool-bypassing `docker compose exec -T db psql` path (peer-auth superuser) so
// it works even when the connection pool is saturated. Shared by the gate and
// cleanOrphanSessions Phase 2.
func zombieAdvisoryHolders(dir string) ([]zombieHolder, error) {
	envFile, err := dotenv.Load(filepath.Join(dir, ".env"))
	if err != nil {
		return nil, fmt.Errorf("load .env for docker psql: %w", err)
	}
	dbName := "statbus_local"
	if v, ok := envFile.Get("POSTGRES_APP_DB"); ok && v != "" {
		dbName = v
	}
	adminUser := "postgres"
	if v, ok := envFile.Get("POSTGRES_ADMIN_USER"); ok && v != "" {
		adminUser = v
	}
	q, buildErr := compose.CommandContext(context.Background(), dir, "exec", "-T", "db",
		"psql", "-U", adminUser, "-d", dbName, "-t", "-A", "-F", "|", "-c", `
		SELECT a.pid, COALESCE(a.application_name, '')
		  FROM pg_stat_activity a
		  JOIN pg_locks l ON l.pid = a.pid
		 WHERE l.locktype = 'advisory'
		   AND l.granted
		   AND a.datname = current_database()
		   AND a.pid <> pg_backend_pid()
		 ORDER BY a.pid;`)
	if buildErr != nil {
		return nil, fmt.Errorf("construct advisory-lock holder query: %w", buildErr)
	}
	out, err := q.Output()
	if err != nil {
		return nil, fmt.Errorf("query advisory-lock holders: %w", err)
	}
	var zombies []zombieHolder
	for _, line := range strings.Split(strings.TrimSpace(string(out)), "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		parts := strings.SplitN(line, "|", 2)
		if len(parts) != 2 {
			continue
		}
		backendPID, perr := strconv.Atoi(strings.TrimSpace(parts[0]))
		if perr != nil {
			continue
		}
		appName := strings.TrimSpace(parts[1])
		if z, reason := classifyAdvisoryHolder(appName, procAlive); z {
			zombies = append(zombies, zombieHolder{BackendPID: backendPID, AppName: appName, Reason: reason})
		}
	}
	return zombies, nil
}

// sessionsVerdictKind is the tri-state outcome of a sessions probe (STATBUS-139).
// The pre-139 code collapsed all three onto a single bool, so "cannot verify" and
// "verified dirty" were indistinguishable — correct for the GATE (can't verify →
// run cleanup) but WRONG for the VERDICT after cleanup, where a probe that merely
// couldn't get a connection slot became a hard "still saturated" false alarm.
type sessionsVerdictKind int

const (
	sessionsClean        sessionsVerdictKind = iota // no leaked backends, no zombie holders — verified
	sessionsDirty                                   // leaked backends and/or zombie holders — verified
	sessionsUnverifiable                            // the probe itself failed (e.g. DB unreachable)
)

// sessionsVerdict carries the tri-state plus the EVIDENCE (STATBUS-139 (d)): the
// leaked count, the zombie pids, or the probe error — so a failure names WHAT was
// observed and 'draining' is distinguishable from 'wedged'.
type sessionsVerdict struct {
	kind     sessionsVerdictKind
	leaked   int
	zombies  []zombieHolder
	probeErr error
}

// classifySessions is the PURE tri-state mapping (STATBUS-139 (b)) — no I/O, so it
// is unit-tested directly. A probe error is UNVERIFIABLE (retry), never dirty; a
// clean read requires BOTH zero leaked and zero zombies; anything else is verified
// DIRTY with its counts.
func classifySessions(leaked int, zombies []zombieHolder, probeErr error) sessionsVerdict {
	if probeErr != nil {
		return sessionsVerdict{kind: sessionsUnverifiable, probeErr: probeErr}
	}
	if leaked == 0 && len(zombies) == 0 {
		return sessionsVerdict{kind: sessionsClean}
	}
	return sessionsVerdict{kind: sessionsDirty, leaked: leaked, zombies: zombies}
}

// describe renders the observed evidence for the operator-facing message.
func (v sessionsVerdict) describe() string {
	switch v.kind {
	case sessionsClean:
		return "sessions clean (no leaked migrate backends, no zombie advisory holders)"
	case sessionsDirty:
		pids := make([]string, len(v.zombies))
		for i, z := range v.zombies {
			pids[i] = strconv.Itoa(z.BackendPID)
		}
		return fmt.Sprintf("%d leaked migrate backend(s); %d zombie advisory holder(s) on pid(s) [%s]",
			v.leaked, len(v.zombies), strings.Join(pids, ", "))
	case sessionsUnverifiable:
		return fmt.Sprintf("sessions state could not be verified (probe error: %v)", v.probeErr)
	default:
		return "unknown sessions verdict"
	}
}

// countLeakedOrphans counts aged psql-subprocess zombies (a killed migrate.Up's
// psql children still running TRUNCATE/INSERT/CALL on statistical_* tables >5min).
// Match BOTH the libpq default 'psql' and the task-#14 'statbus-migrate-sql%' tag;
// the worker (application_name='worker') legitimately runs CALL
// worker.statistical_*_reduce for minutes on Norway-sized data, so filtering by
// app_name avoids false-positive cleanup-failures during healthy operation.
//
// STATBUS-139 (a): runs on the pool-BYPASSING `docker compose exec -T db psql`
// peer-auth path (same transport as zombieAdvisoryHolders + cleanOrphanSessions),
// NOT the pool-limited migrate.PsqlCommand external path the pre-139 probe used. The
// observer must not ride the observed resource: during a post-restart reconnection
// burst on a small max_connections box, the external path can't get a slot → the old
// probe returned a false 'saturated' during the exact condition it existed to judge.
func countLeakedOrphans(dir string) (int, error) {
	envFile, err := dotenv.Load(filepath.Join(dir, ".env"))
	if err != nil {
		return 0, fmt.Errorf("load .env for docker psql: %w", err)
	}
	dbName := "statbus_local"
	if v, ok := envFile.Get("POSTGRES_APP_DB"); ok && v != "" {
		dbName = v
	}
	adminUser := "postgres"
	if v, ok := envFile.Get("POSTGRES_ADMIN_USER"); ok && v != "" {
		adminUser = v
	}
	q, buildErr := compose.CommandContext(context.Background(), dir, "exec", "-T", "db",
		"psql", "-U", adminUser, "-d", dbName, "-t", "-A", "-c", `
		SELECT count(*) FROM pg_stat_activity
		  WHERE datname = current_database()
		    AND state IN ('active', 'idle in transaction')
		    AND query_start < now() - interval '5 minutes'
		    AND (application_name = 'psql' OR application_name LIKE 'statbus-migrate-sql%')
		    AND (query ILIKE '%TRUNCATE %statistical_%'
		         OR query ILIKE '%INSERT INTO %statistical_%'
		         OR query ILIKE '%CALL %statistical_%');`)
	if buildErr != nil {
		return 0, fmt.Errorf("construct leaked-backend query: %w", buildErr)
	}
	out, err := q.Output()
	if err != nil {
		return 0, fmt.Errorf("query leaked migrate backends (docker-exec): %w", err)
	}
	leaked, err := strconv.Atoi(strings.TrimSpace(string(out)))
	if err != nil {
		return 0, fmt.Errorf("parse leaked-backend count %q: %w", strings.TrimSpace(string(out)), err)
	}
	return leaked, nil
}

// probeSessionsVerdict produces the tri-state verdict from the two pool-INDEPENDENT
// docker-exec probes (leaked-orphan count + zombie advisory holders). Either probe
// erroring → UNVERIFIABLE (never a false dirty). STATBUS-139.
func probeSessionsVerdict(dir string) sessionsVerdict {
	leaked, err := countLeakedOrphans(dir)
	if err != nil {
		return classifySessions(0, nil, err)
	}
	// Zombie advisory-lock holders — empty-app OR dead-PID-tagged statbus-migrate-<pid>
	// (STATBUS-055). PID-liveness needs Go, not SQL; SHARED with cleanOrphanSessions
	// Phase 2 so the verdict detects EXACTLY what Phase 2 reclaims.
	zombies, err := zombieAdvisoryHolders(dir)
	if err != nil {
		return classifySessions(0, nil, err)
	}
	return classifySessions(leaked, zombies, nil)
}

// checkSessionsClean is the GATE predicate (step-table + the recovery pre-check at
// :328). Conservative-false on anything but a verified-clean read: unverifiable OR
// dirty → run cleanup. This bool is CORRECT for the gate ("can't verify → clean up")
// but must NOT be used as the post-cleanup VERDICT — that path uses the tri-state
// (probeSessionsVerdict) so an unverifiable probe retries instead of hard-failing
// (STATBUS-139 defect 1: verdict-role conflation).
func checkSessionsClean(dir string) bool {
	return probeSessionsVerdict(dir).kind == sessionsClean
}

// Bounded settle window for the post-cleanup sessions verdict (STATBUS-139 (c)).
// Slot release after pg_terminate_backend AND a post-restart reconnection burst are
// ASYNC wrt the SQL return, so a single probe races the drain; re-probe on a bounded
// loop and succeed on the first clean read. Cap sized for a reconnection burst on a
// small (max_connections=30) box — longer than the pre-139 fixed 2s.
//
// sessionsSettleMaxKillAttempts is STATBUS-149's REQUIRED bound on the settle
// loop's kill authority (below): a zombie advisory holder that reappears after
// being killed (the 173→312→442 escalation this ticket investigated — a genuine
// regenerating source, mechanism not yet pinned) must FAIL LOUDLY once it has
// happened this many times, never be silently re-killed forever. Without the
// bound, kill-in-loop would convert a regenerating leak into a quiet success —
// exactly the finding this ticket exists to keep visible, not paper over.
const (
	sessionsSettleInterval        = 4 * time.Second
	sessionsSettleCap             = 48 * time.Second
	sessionsSettleMaxKillAttempts = 5
)

// The confirmed rollback-resurrection failure overlapped an expected 30-second
// source-daemon restart. Allow one full extra restart window, while keeping the
// operator command bounded if PostgreSQL never returns.
const (
	phase1TerminateRetryInterval = 2 * time.Second
	phase1TerminateRetryCap      = 60 * time.Second
)

// cleanOrphanSessions terminates leaked backends from prior crashed
// upgrade attempts so the next migrate-up has free connection slots.
//
// Connects via `docker compose exec -T db psql -U postgres`, NOT
// migrate.PsqlCommand. Critical: when max_connections is exhausted,
// ordinary-role external connections fail; reserved slots require a
// superuser-authenticated connection, not merely a postgres database target.
//
// Connecting *inside* the container as postgres uses the local Unix socket;
// pg_hba.conf grants local postgres trust authentication. This still occupies
// a PostgreSQL connection slot, but the superuser can use reserved slots when
// ordinary-role TCP connections cannot. It does not depend on Caddy's route.
//
// TWO-PHASE design:
//
//	Phase 1 — heuristic kill via SQL alone:
//	  1a. Backend > 2 minutes old in active or idle-in-transaction state
//	      (orphaned subprocess connections from killed migrate-up runs).
//	  1b. Backend running a query touching statistical_history (the
//	      heavy migration that gets caught in the timeout loop on
//	      at-scale data — usually subprocess-level).
//
//	Phase 2 — advisory-lock holder triage with PID liveness:
//	  Pure SQL can't probe host-side process liveness. Phase 1's
//	  heuristic misses the most damaging zombie type: an IDLE backend
//	  holding the migrate_up advisory lock (post-acquire, between SQL
//	  statements) whose owning Go process died. The session is in
//	  state='idle' which Phase 1 explicitly avoids — killing healthy
//	  idle sessions would be unsafe.
//
//	  Phase 2 queries advisory-lock holders, parses the
//	  application_name marker (set by migrate.acquireAdvisoryLock as
//	  'statbus-migrate-<PID>'), and runs syscall.Kill(PID, 0) per
//	  candidate. ESRCH → owner is dead → zombie → terminate. Empty
//	  application_name → pre-rc.07 binary or unknown client → also
//	  terminate. Live PID → legitimate work, skip.
//
//	  This is what protects a healthy 30-minute migration whose
//	  parent connection is idle for most of the wall-clock time:
//	  the marker resolves to a live PID, cleanup skips it.
//
// Bounded settle loop + tri-state recheck after both phases (STATBUS-139).
// Slot release is async, so we re-probe (pool-independent docker-exec) up to
// sessionsSettleCap and succeed on the first verified-clean read. A hard fail only
// on a VERIFIED verdict that names what was observed (leaked count / zombie pids /
// probe error) — never a bare 'saturated' from a probe that itself couldn't get a
// slot. This is NOT silent retry: the terminal failure still surfaces the evidence.
//
// Idempotent: on a healthy system Phase 1's WHERE clause matches zero
// rows, Phase 2's advisory-lock query matches zero, and the recheck
// passes cleanly. Self-targeting is excluded via
// `pid <> pg_backend_pid()`.
//
// Orphan-class split (task #14): this is the RECOVERY-TIME half. It cleans a
// migrate psql backend orphaned because the OWNING Go process itself died
// mid-migrate (service OOM / host SIGKILL / reboot) — no runCommandToLog timeout
// fired, so the in-line terminate-on-timeout (upgrade.terminateMigrateOrphan)
// never ran. The two are complementary; Phase 1 now matches BOTH the libpq
// default 'psql' and the #14 tag 'statbus-migrate-sql%' so it catches the
// orphan whichever binary started the migrate.

// terminateZombieAdvisoryHolders issues pg_terminate_backend for every zombie
// in the given list (logging each one loudly: pid + classification reason —
// STATBUS-149, so an instrumented run documents the kill cadence for free),
// via the same docker-exec superuser path the rest of this file uses. Returns
// the count killed. No-op (0, nil) on an empty list. Shared by
// cleanOrphanSessions's initial Phase 2 pass AND its settle-loop re-kill
// (STATBUS-149) — ONE kill code path, so they can never drift into different
// kill logic ("no new classification arms").
func terminateZombieAdvisoryHolders(dir, adminUser, dbName string, zombies []zombieHolder) (int, error) {
	if len(zombies) == 0 {
		return 0, nil
	}
	pidsToKill := make([]int, 0, len(zombies))
	for _, h := range zombies {
		fmt.Printf("  Advisory-lock holder PID %d (%s): %s → terminating\n", h.BackendPID, h.AppName, h.Reason)
		pidsToKill = append(pidsToKill, h.BackendPID)
	}
	sqlPids := make([]string, len(pidsToKill))
	for i, p := range pidsToKill {
		sqlPids[i] = strconv.Itoa(p)
	}
	killSQL := fmt.Sprintf(`SELECT pg_terminate_backend(pid), pid FROM pg_stat_activity WHERE pid IN (%s);`,
		strings.Join(sqlPids, ","))
	killCmd, buildErr := compose.CommandContext(context.Background(), dir, "exec", "-T", "db",
		"psql", "-U", adminUser, "-d", dbName, "-c", killSQL)
	if buildErr != nil {
		return 0, fmt.Errorf("construct pg_terminate_backend command: %w", buildErr)
	}
	killCmd.Stdout = os.Stdout
	killCmd.Stderr = os.Stderr
	if err := killCmd.Run(); err != nil {
		return 0, fmt.Errorf("pg_terminate_backend: %w", err)
	}
	return len(pidsToKill), nil
}

// settleLoopMayKillAgain is STATBUS-149's pure bound check: the settle loop
// below may issue another zombie-kill attempt only while under
// sessionsSettleMaxKillAttempts. Extracted so the bound itself is
// Docker-free unit-tested (the "bound trips at N+1" case), independent of
// the loop's own docker-exec plumbing.
func settleLoopMayKillAgain(killAttempts, maxKillAttempts int) bool {
	return killAttempts < maxKillAttempts
}

// regeneratingZombieError is STATBUS-149's bounded-exhaustion message: a
// zombie advisory holder that keeps reappearing after being killed is a
// regenerating source, not a one-off leak — kill-in-loop must fail loudly
// once the bound is hit rather than silently mask it as eventual success.
// Pure (no I/O) so the exact wording is unit-tested directly.
func regeneratingZombieError(totalKilled, killAttempts int, last sessionsVerdict) error {
	return fmt.Errorf(
		"zombie advisory-lock source is REGENERATING (%d killed across %d attempt(s), still appearing) — "+
			"not a one-off leak; the underlying source needs investigation (STATBUS-149), not another kill. "+
			"Last observed: %s. Check `journalctl --user -u 'statbus-upgrader@*'` for the underlying cause, then run %s",
		totalKilled, killAttempts, last.describe(), diskpolicy.RerunCommand())
}

const phase1TerminateSQL = `
	SELECT pg_terminate_backend(pid), pid, query_start, left(query, 80) AS query
	  FROM pg_stat_activity
	 WHERE datname = current_database()
	   AND pid <> pg_backend_pid()
	   AND (application_name = 'psql' OR application_name LIKE 'statbus-migrate-sql%')
	   AND (
		   (state IN ('active', 'idle in transaction')
		    AND query_start < now() - interval '2 minutes')
		   OR
		   query ILIKE '%statistical_history%'
	   );`

func waitForInstallDBHealth(dir string, deadline time.Time, interval time.Duration) bool {
	for {
		// Reuse the install step's existing Docker-health predicate. The database
		// health check is backed by the container's pg_isready probe, so a
		// restarting PostgreSQL remains "starting" until it accepts connections.
		if checkDBHealthy(dir) {
			return true
		}
		remaining := time.Until(deadline)
		if remaining <= 0 {
			return false
		}
		if interval > remaining {
			interval = remaining
		}
		time.Sleep(interval)
	}
}

func retryablePhase1DBConnectionFailure(err error, output []byte) bool {
	var exitErr *exec.ExitError
	if !errors.As(err, &exitErr) {
		return false
	}
	// PostgreSQL documents psql exit 2 as a bad server connection in a
	// non-interactive session. Since this command is the fixed docker-exec psql
	// invocation below, exit 2 is connection-class, not a query result.
	if exitErr.ExitCode() == 2 {
		return true
	}
	lower := strings.ToLower(string(output))
	if !strings.Contains(lower, "psql: error:") {
		return false
	}
	// Retain explicit diagnostics too, because wrappers can occasionally map the
	// inner psql exit to 1 while preserving its connection failure text.
	for _, marker := range []string{
		"connection to server", "connection refused", "database system is shutting down",
		"server closed the connection unexpectedly", "could not connect to server",
	} {
		if strings.Contains(lower, marker) {
			return true
		}
	}
	return false
}

func phase1BackendTerminationCommand(ctx context.Context, dir, adminUser, dbName string) (*exec.Cmd, error) {
	return compose.CommandContext(ctx, dir, "exec", "-T", "db",
		"psql", "-U", adminUser, "-d", dbName, "-c", phase1TerminateSQL)
}

func phase1FailureDetail(err error, output []byte) string {
	detail := strings.TrimSpace(string(output))
	if detail == "" {
		return err.Error()
	}
	return fmt.Sprintf("%v: %s", err, detail)
}

func phase1DatabaseUnavailableError(started time.Time, detail string) error {
	return fmt.Errorf(
		"database remained unavailable for %s; phase 1 pg_terminate_backend could not run: %s",
		time.Since(started).Round(time.Millisecond), detail)
}

func runPhase1BackendTerminationWithRetry(dir, adminUser, dbName string, timeout, interval time.Duration) error {
	started := time.Now()
	deadline := started.Add(timeout)
	if !waitForInstallDBHealth(dir, deadline, interval) {
		return fmt.Errorf(
			"database remained unavailable for %s; phase 1 pg_terminate_backend could not run because the database health check never became ready",
			time.Since(started).Round(time.Millisecond))
	}

	lastConnectionDetail := "database connection did not become available before the retry deadline"
	for attempt := 1; ; attempt++ {
		if !time.Now().Before(deadline) {
			return phase1DatabaseUnavailableError(started, lastConnectionDetail)
		}
		ctx, cancel := context.WithDeadline(context.Background(), deadline)
		phase1, buildErr := phase1BackendTerminationCommand(ctx, dir, adminUser, dbName)
		if buildErr != nil {
			cancel()
			return fmt.Errorf("construct orphan-session cleanup command: %w", buildErr)
		}
		output, runErr := phase1.CombinedOutput()
		deadlineErr := ctx.Err()
		cancel()
		if runErr == nil {
			if len(output) > 0 {
				_, _ = os.Stdout.Write(output)
			}
			return nil
		}
		if deadlineErr != nil {
			return phase1DatabaseUnavailableError(started, lastConnectionDetail)
		}
		if !retryablePhase1DBConnectionFailure(runErr, output) {
			return fmt.Errorf(
				"phase 1 pg_terminate_backend failed and is not a retryable database connection failure: %s",
				phase1FailureDetail(runErr, output))
		}
		lastConnectionDetail = phase1FailureDetail(runErr, output)

		if time.Now().Before(deadline) {
			fmt.Fprintf(os.Stderr,
				"  Database connection unavailable during phase 1 pg_terminate_backend (attempt %d): %s; waiting for database health before retry\n",
				attempt, phase1FailureDetail(runErr, output))
			remaining := time.Until(deadline)
			if interval > remaining {
				interval = remaining
			}
			if interval > 0 {
				time.Sleep(interval)
			}
			if waitForInstallDBHealth(dir, deadline, interval) {
				continue
			}
		}
		return phase1DatabaseUnavailableError(started, lastConnectionDetail)
	}
}

func cleanOrphanSessions(dir string) error {
	envFile, err := dotenv.Load(filepath.Join(dir, ".env"))
	if err != nil {
		return fmt.Errorf("load .env for docker psql: %w", err)
	}
	dbName := "statbus_local"
	if v, ok := envFile.Get("POSTGRES_APP_DB"); ok && v != "" {
		dbName = v
	}
	adminUser := "postgres"
	if v, ok := envFile.Get("POSTGRES_ADMIN_USER"); ok && v != "" {
		adminUser = v
	}

	// Phase 1: heuristic kill of obvious zombies.
	// CRITICAL: filter by application_name to avoid terminating legitimate
	// worker connections. The worker (application_name='worker') runs CALL
	// worker.statistical_*_reduce as part of normal task processing — those
	// reduces match the statistical_history pattern AND can run for >2 minutes
	// on Norway-sized data, so without this filter Phase 1 would aggressively
	// terminate healthy worker connections. Migrate.Up's psql subprocesses are
	// tagged statbus-migrate-sql-<pid> (task #14, via PGAPPNAME); pre-#14
	// binaries left the libpq default 'psql'. Match BOTH so we still clean a
	// SIGKILL'd migrate zombie regardless of which binary started it.
	if err := runPhase1BackendTerminationWithRetry(
		dir, adminUser, dbName, phase1TerminateRetryCap, phase1TerminateRetryInterval,
	); err != nil {
		return err
	}

	// Phase 2: reclaim zombie advisory-lock holders (empty-app or dead-PID-tagged
	// statbus-migrate-<pid>) via the SHARED detection (STATBUS-055) — the same
	// zombieAdvisoryHolders helper the gate (checkSessionsClean) uses to decide
	// whether to run this cleanup, so the gate can never be blind to what this
	// kills. The kill authority stays HERE, in terminateZombieAdvisoryHolders —
	// STATBUS-149 reuses this SAME kill code path from the settle loop below, so
	// the two can never drift into different kill logic.
	zombies, err := zombieAdvisoryHolders(dir)
	if err != nil {
		return fmt.Errorf("phase 2 detect zombie advisory holders: %w", err)
	}
	if _, err := terminateZombieAdvisoryHolders(dir, adminUser, dbName, zombies); err != nil {
		return fmt.Errorf("phase 2 pg_terminate_backend: %w", err)
	}

	// Bounded settle loop (STATBUS-139), now WITH KILL AUTHORITY (STATBUS-149):
	// re-probe the tri-state verdict on the pool-INDEPENDENT docker-exec transport
	// and SUCCEED on the first verified-clean read. Slot release + a post-restart
	// reconnection burst are async wrt the pg_terminate_backend return, so a single
	// probe races the drain — the pre-139 bug that turned a self-resolving
	// transient into a hard 'still saturated' exit-1. We probe immediately (fast
	// path: already clean → no wait), then poll every sessionsSettleInterval up to
	// sessionsSettleCap. On timeout we FAIL naming what was actually observed
	// (last.describe(): leaked count / zombie pids / probe error) — distinguishing
	// 'draining' (retried, then genuinely wedged) from a probe that couldn't verify.
	//
	// STATBUS-149: pre-149, this loop only re-PROBED — probeSessionsVerdict shares
	// zombieAdvisoryHolders with Phase 2 above, so it correctly RE-CLASSIFIED any
	// zombie appearing after Phase 2's one-shot kill, but had no way to reclaim it
	// (the settle-loop-only zombie was the exact 149 finding: pid 442 was never
	// killed because nothing in this loop ever called terminateZombieAdvisoryHolders
	// on it). Now: any zombie the probe sees gets the SAME kill Phase 2 already
	// performs — no new classification arms, same code path
	// (terminateZombieAdvisoryHolders) — bounded at sessionsSettleMaxKillAttempts.
	// The bound is REQUIRED, not incidental: a regenerating source (the
	// 173→312→442 escalation this ticket investigated) killed in an unbounded loop
	// would eventually "succeed" by outlasting the settle window while never
	// actually fixing anything — converting a real, still-unexplained leak into
	// silent green. Exceeding the bound fails loudly instead, naming exactly how
	// many were killed and how many attempts it took, so the regenerating source
	// stays visible rather than getting laundered into a passing step.
	deadline := time.Now().Add(sessionsSettleCap)
	var last sessionsVerdict
	killAttempts := 0
	totalKilled := 0
	for {
		last = probeSessionsVerdict(dir)
		if last.kind == sessionsClean {
			return nil
		}
		if last.kind == sessionsDirty && len(last.zombies) > 0 {
			if !settleLoopMayKillAgain(killAttempts, sessionsSettleMaxKillAttempts) {
				return regeneratingZombieError(totalKilled, killAttempts, last)
			}
			n, err := terminateZombieAdvisoryHolders(dir, adminUser, dbName, last.zombies)
			if err != nil {
				return fmt.Errorf("settle-loop zombie re-kill (attempt %d): %w", killAttempts+1, err)
			}
			killAttempts++
			totalKilled += n
		}
		if !time.Now().Before(deadline) {
			break
		}
		time.Sleep(sessionsSettleInterval)
	}
	return fmt.Errorf(
		"database sessions did not settle within %s after cleanOrphanSessions — %s. "+
			"Check `journalctl --user -u 'statbus-upgrader@*'` for the underlying cause, then run %s",
		sessionsSettleCap, last.describe(), diskpolicy.RerunCommand())
}

// checkSeedRestored is the Seed step's done-check. The seed restore
// (pg_restore --clean) is a fast path for a database nothing has touched yet:
// restoring over existing data or a migrated schema destroys data or collides
// with the sql_saga objects (STATBUS-018). So the step is done unless the
// database is fresh, as read by seedFreshness.
//
// A database that could not be read is not done either: runSeedRestore reads
// it again and stops the install with that error (STATBUS-514), so the
// restore never runs over a database whose contents are unknown.
func checkSeedRestored(dir string) bool {
	// Explicit operator/harness control: migrate from scratch without fetching
	// or restoring a seed, even when the database is genuinely empty.
	if os.Getenv("STATBUS_DB_SEED_NO_FETCH") == "1" {
		fmt.Println("  STATBUS_DB_SEED_NO_FETCH=1 — skipping seed fetch and restore; full migrations will run.")
		return true
	}
	// Services not running yet: the Services step must run first.
	if !checkDBHealthy(dir) {
		return true
	}
	fresh, err := seedFreshness(dir)
	return err == nil && !fresh
}

// seedFreshnessTables are the tables whose contents decide whether the
// database is fresh: db.migration (any applied migration means the schema is
// in use) and the four user-facing tables the harness's
// assert_demo_data_present checks (any row means real data). Adding tables to
// the demo dataset requires updating both.
var seedFreshnessTables = []string{
	"db.migration",
	"public.statistical_unit",
	"public.legal_unit",
	"public.establishment",
	"public.import_job",
}

// seedFreshness reports whether the database is fresh: none of
// seedFreshnessTables holds a row. It decides from one direct read, with no
// waiting: the first query lists which of the tables exist (to_regclass
// answers NULL for a missing table or schema instead of failing), the second
// asks whether any existing one holds a row. A table that does not exist yet
// holds no rows.
//
// Any query error is returned as an error, never as fresh: the seed restore
// is destructive, so it runs only on a database that answered empty.
func seedFreshness(dir string) (bool, error) {
	quoted := make([]string, len(seedFreshnessTables))
	for i, t := range seedFreshnessTables {
		quoted[i] = sqlLiteral(t)
	}
	out, err := runInstallSQL(dir, fmt.Sprintf(
		"SELECT coalesce(string_agg(t, ',' ORDER BY ord), '') FROM unnest(ARRAY[%s]) WITH ORDINALITY AS u(t, ord) WHERE to_regclass(t) IS NOT NULL;",
		strings.Join(quoted, ",")))
	if err != nil {
		return false, fmt.Errorf("read which database tables exist: %w", err)
	}
	listed := strings.TrimSpace(out)
	if listed == "" {
		return true, nil
	}
	var probes []string
	for _, t := range strings.Split(listed, ",") {
		if !slices.Contains(seedFreshnessTables, t) {
			return false, fmt.Errorf("read which database tables exist: unexpected answer %q", listed)
		}
		probes = append(probes, "SELECT 1 FROM "+t)
	}
	out, err = runInstallSQL(dir, "SELECT EXISTS ("+strings.Join(probes, " UNION ALL ")+");")
	if err != nil {
		return false, fmt.Errorf("read whether the database holds rows: %w", err)
	}
	switch strings.TrimSpace(out) {
	case "f":
		return true, nil
	case "t":
		return false, nil
	default:
		return false, fmt.Errorf("read whether the database holds rows: unexpected answer %q", strings.TrimSpace(out))
	}
}

// errSeedUnavailable / errSeedFallback are the two NON-FATAL outcomes of the
// Seed step (runSeedRestore). Both degrade to full migrations, but NEITHER may
// be reported as DONE: a swallowed seed failure that reads as success is the
// exact STATBUS-018 silent ~10x-slowdown class. errSeedUnavailable is
// calm-and-expected (no seed image published for this commit — fresh repos /
// private forks); errSeedFallback is LOUD (a seed image exists but pg_restore
// errored, which is unexpected once the gate only lets seed run on a fresh
// schema). stepRunOutcome maps them to the install loop's reported status.
var (
	errSeedUnavailable = errors.New("no seed image available; running full migrations")
	errSeedFallback    = errors.New("seed restore failed; falling back to full migrations")
)

// stepRunOutcome maps a step's run() error to the line the install loop prints
// and whether the failure halts the install. It is the pure guard for the
// STATBUS-018 invariant: a non-nil restore error is NEVER reported as DONE.
// Only the two Seed sentinels are non-fatal; every other error is fatal (the
// loop prints "FAILED: <err>" and stops — also never DONE). Kept pure + here so
// the invariant is unit-pinned rather than buried in the loop.
func stepRunOutcome(runErr error) (line string, fatal bool) {
	switch {
	case runErr == nil:
		return "DONE", false
	case errors.Is(runErr, errSeedFallback):
		return "FAILED — falling back to full migrations", false
	case errors.Is(runErr, errSeedUnavailable):
		return "no seed image — full migrations will run", false
	default:
		return "", true // fatal: caller prints "FAILED: <err>" and halts
	}
}

// runSeedRestore fetches the seed from the published statbus-seed image
// and restores it into the database. This makes `migrate up` fast — only
// migrations newer than the seed need to run. Non-fatal throughout: a missing
// image (errSeedUnavailable) or a failed restore (errSeedFallback) both degrade
// to runMigrations, which replays all migrations from scratch. Per STATBUS-018
// the two are distinguished — the missing-image path is calm/expected, the
// failed-restore path is loud — and neither is ever reported as DONE.
func runSeedRestore(dir string) error {
	// Guard the destructive path too, including direct callers outside the
	// install step table. The step check normally prevents reaching this point.
	if os.Getenv("STATBUS_DB_SEED_NO_FETCH") == "1" {
		fmt.Println("  STATBUS_DB_SEED_NO_FETCH=1 — skipping seed fetch and restore; full migrations will run.")
		return nil
	}

	// The restore is destructive: run it only on a database that answered
	// empty. A failed read stops the install here (checkSeedRestored passes an
	// unreadable database on to this point so the error is reported).
	fresh, err := seedFreshness(dir)
	if err != nil {
		return fmt.Errorf("cannot tell whether the database is fresh, so the seed restore did not run: %w. Check the database (db) container, then run %s", err, diskpolicy.RerunCommand())
	}
	if !fresh {
		return fmt.Errorf("the database holds rows or applied migrations, so the seed restore did not run")
	}

	sb := filepath.Join(dir, "sb")

	// Fetch seed from the published image, named by the tag `sb db seed fetch` pulls.
	fmt.Printf("  Fetching seed from the seed image %s ...\n", seedImageRef(resolveSeedCommitShort(dir)))
	if err := runCmdDir(dir, sb, "db", "seed", "fetch"); err != nil {
		// LEG 1 — no seed image for this commit (fresh repos / private forks).
		// Calm + expected: full migrations run next and do the real work.
		fmt.Println("  No seed image available — full migrations will run.")
		return errSeedUnavailable
	}

	// Restore into the default database (configured in .env).
	fmt.Println("  Restoring seed...")
	if err := runCmdDir(dir, sb, "db", "seed", "restore"); err != nil {
		// LEG 2 — seed image present but pg_restore ERRORED. The fast path is
		// lost; full migrations (~10x slower) run instead. This is UNEXPECTED
		// on a genuinely fresh schema (seedFreshness gates seed OFF once any
		// migration has touched the DB — STATBUS-018), so announce it
		// loudly. Non-fatal, but NEVER reported as DONE.
		fmt.Println("  ============================================================")
		fmt.Println("  ⚠ SEED FAST-PATH LOST — seed image present but pg_restore failed.")
		fmt.Printf("     Cause: %v\n", err)
		fmt.Println("     Falling back to FULL MIGRATIONS (~10x slower).")
		fmt.Println("     Unexpected on a fresh database — worth investigating.")
		fmt.Println("  ============================================================")
		return classifySeedRestoreError(err)
	}

	return nil
}

// classifySeedRestoreError pins the install-side subprocess boundary: every
// restore failure, including the dedicated incompatible-cache exit, is a loud
// but non-fatal loss of the fast path. The database is still safe for the next
// step, which runs all migrations.
func classifySeedRestoreError(err error) error {
	if err == nil {
		return nil
	}
	return errSeedFallback
}

func runMigrations(dir string) error {
	sb := filepath.Join(dir, "sb")
	return runCmdDir(dir, sb, "migrate", "up", "--verbose")
}

// runLoadJWT makes the database's JWT signing secret equal to .env.credentials.
// A different secret is updated and reported, because every token signed with
// the old one stops working: users who were signed in must sign in again. A
// first write (no secret yet) is the ordinary new-database case and says
// nothing. A database whose secret cannot be read stops the install: install
// needs that database (STATBUS-439).
func runLoadJWT(dir string) error {
	desired, err := desiredJWTSecret(dir)
	if err != nil {
		return err
	}
	stored, err := readStoredJWTSecret(dir)
	if err != nil {
		return fmt.Errorf("could not read the JWT signing secret from the database: %w", err)
	}
	if jwtSecretsMatch(stored, desired) {
		return nil
	}
	if err := writeJWTSecret(dir); err != nil {
		return err
	}
	updated, err := readStoredJWTSecret(dir)
	if err != nil || !jwtSecretsMatch(updated, desired) {
		return fmt.Errorf("JWT signing secret was not reconciled with .env.credentials")
	}
	if stored != "" {
		fmt.Println("  The JWT signing secret in the database differed from .env.credentials and was updated; users who were signed in must sign in again.")
	}
	return nil
}

var writeJWTSecret = ensureJWTSecret

func runCreateUsers(dir string) error {
	src, err := resolveUsersSource(dir)
	if err != nil {
		return err
	}
	if src.isFile() {
		announceUsersSource(src)
		if err := importUsersSourceIntoProject(dir, src); err != nil {
			return err
		}
		missing, err := missingFileUsers(dir, src.users)
		if err != nil {
			return err
		}
		// Existing accounts are left unchanged: an operator who changed a
		// password in the web interface keeps it.
		if len(missing) > 0 {
			if err := createInstallUsers(dir, missing); err != nil {
				return err
			}
		}
		fmt.Printf("  Created %d users from %s; %d already existed and were left unchanged.\n", len(missing), src.path, len(src.users)-len(missing))
		return nil
	}
	if !installCanAsk() {
		return missingUsersRefusal()
	}
	fmt.Println("  Create the first administrator. Everyone else is invited from the web interface.")
	email := administratorPrompt("  Email", "")
	name := administratorPrompt("  Name", "")
	if email == "" || name == "" {
		return fmt.Errorf("enter both an email and a name; run the same install command again")
	}
	offered := newAdministratorPasswordFn()
	useOffered := askUseOfferedAdministratorPasswordFn(email)
	var password string
	if useOffered {
		password = offered
	} else {
		password, err = askAdministratorPasswordFn()
		if err != nil {
			return err
		}
	}
	admin := userEntry{email: email, displayName: name, password: password, role: "admin_user"}
	if err := createInstallUsers(dir, []userEntry{admin}); err != nil {
		return err
	}
	if useOffered {
		showAdministratorPassword(email, password, filepath.Join(dir, ".users.yml"))
	}
	fmt.Printf("  Created administrator %s.\n", email)
	// A failure to save is reported loudly but does not stop the install: the
	// administrator exists and can sign in; only the reuse record is missing.
	if err := persistInteractiveAdministrator(dir, admin); err != nil {
		fmt.Printf("⚠ USERS: %v\n", err)
	}
	return nil
}

// questionnairePrompt is the seam for the interactive deployment questions.
var questionnairePrompt = prompt

// confirmQuestionnaireAnswers shows the answers the installation will be
// configured with and asks for acceptance; Enter or y accepts. Any other
// answer sends the operator back through the questions with these answers as
// the defaults. Nothing is written before acceptance.
func confirmQuestionnaireAnswers(content string) bool {
	// install.sh captures ordinary output into the support log, so the
	// summary is marked the way the certificate notice is: the operator must
	// be able to read the values being accepted.
	notice := func(message string) {
		fmt.Println(message)
		installTTYPrompt("%s", message)
	}
	fmt.Println()
	notice("  These answers will be used for this installation:")
	for _, line := range installinput.ReviewLines(content) {
		notice(fmt.Sprintf("    %s: %s", line.Label, line.Value))
	}
	fmt.Println()
	fmt.Print("  Use these answers? [Y/n]: ")
	installTTYPromptAnswer("%s", "  Use these answers? [Y/n]: ")
	answer, _ := bufio.NewReader(os.Stdin).ReadString('\n')
	answer = strings.ToLower(strings.TrimSpace(answer))
	return answer == "" || answer == "y" || answer == "yes"
}

// confirmQuestionnaireAnswersFn is the seam the interactive tests use to
// accept or reject the review without a terminal.
var confirmQuestionnaireAnswersFn = confirmQuestionnaireAnswers

// administratorPrompt and askAdministratorPasswordFn are the seams for the
// first-administrator questions (visible email/name, hidden password).
var administratorPrompt = prompt

// askAdministratorPasswordFn is the seam for the hidden-password prompt the
// operator chooses instead of the generated password.
var askAdministratorPasswordFn = func() (string, error) { return askAdministratorPassword(readAdministratorPassword) }

// newAdministratorPasswordFn is the seam for the offered first-administrator
// password.
var newAdministratorPasswordFn = randomAdministratorPassword

// askUseOfferedAdministratorPasswordFn is the seam for the offer to use the
// random password instead of typing one twice.
var askUseOfferedAdministratorPasswordFn = askUseOfferedAdministratorPassword

// administratorPasswordLength matches the other generated credentials in
// cli/internal/config (postgres roles, dashboard), so the first administrator
// gets the same strength.
const administratorPasswordLength = 20

// randomAdministratorPassword returns a cryptographically random
// alphanumeric password, the shape config.randomString produces for the
// installer's other credentials.
func randomAdministratorPassword() string {
	const chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
	result := make([]byte, administratorPasswordLength)
	for i := range result {
		n, err := rand.Int(rand.Reader, big.NewInt(int64(len(chars))))
		if err != nil {
			panic(fmt.Sprintf("crypto/rand failed: %v", err))
		}
		result[i] = chars[n.Int64()]
	}
	return string(result)
}

// openPasswordTerminal reaches the controlling terminal directly. install.sh
// tees stdout and stderr into the support log, so a secret must never travel
// there. Replaced in tests with a buffer.
var openPasswordTerminal = func() (io.WriteCloser, error) {
	return os.OpenFile("/dev/tty", os.O_WRONLY, 0)
}

func passwordTerminalWriter() (io.Writer, func()) {
	tty, err := openPasswordTerminal()
	if err != nil {
		return io.Discard, func() {}
	}
	return tty, func() { _ = tty.Close() }
}

// askUseOfferedAdministratorPassword asks the [Y/n] question, defaulting to
// yes: an unattended Enter accepts the strong generated password.
func askUseOfferedAdministratorPassword(email string) bool {
	question := fmt.Sprintf("  A password has been generated for %s. Use it? [Y/n] ", email)
	fmt.Print(question)
	installTTYPromptAnswer("%s", question)
	line, _ := bufio.NewReader(os.Stdin).ReadString('\n')
	switch strings.ToLower(strings.TrimSpace(line)) {
	case "", "y", "yes":
		return true
	}
	return false
}

// showAdministratorPassword writes the offered password only to
// the controlling terminal. Without one, it never prints the secret anywhere
// (stdout and stderr reach the install log and support bundles) and states
// only where the password is saved and how to show it. usersFile is the
// checkout's .users.yml, the one place it is kept while installed (STATBUS-419).
func showAdministratorPassword(email, password, usersFile string) {
	guide := fmt.Sprintf("  Saved in %s. Show it again with: ./sb users show-password %s\n", usersFile, email)
	tty, err := openPasswordTerminal()
	if err != nil {
		fmt.Print(guide)
		return
	}
	defer func() { _ = tty.Close() }()
	_, _ = fmt.Fprintf(tty, "  Password: %s\n", password)
	_, _ = fmt.Fprint(tty, guide)
}

// errPasswordInterrupted is Ctrl-C during a masked password read.
var errPasswordInterrupted = errors.New("password entry interrupted")

// readMaskedLine reads one line from a terminal in raw mode. Each byte echoes
// one '*' (the owner accepts revealing the length); Backspace or DEL erases
// one; Enter ends the line; Ctrl-C aborts. The caller prints the prompt and
// the trailing newline, and restores the terminal mode.
func readMaskedLine(r io.Reader, echo io.Writer) (string, error) {
	line := make([]byte, 0, 32)
	one := make([]byte, 1)
	for {
		n, err := r.Read(one)
		if n == 1 {
			switch b := one[0]; {
			case b == '\r' || b == '\n':
				return string(line), nil
			case b == 3:
				return "", errPasswordInterrupted
			case b == 127 || b == 8:
				if len(line) > 0 {
					line = line[:len(line)-1]
					if _, werr := echo.Write([]byte("\b \b")); werr != nil {
						return "", werr
					}
				}
			case b < 32:
				// Ignore other control bytes.
			default:
				line = append(line, b)
				if _, werr := echo.Write([]byte("*")); werr != nil {
					return "", werr
				}
			}
		}
		if err != nil {
			if err == io.EOF {
				return string(line), nil
			}
			return "", err
		}
	}
}

// readAdministratorPassword puts the terminal in raw mode before publishing
// the prompt: a PTY client may send input as soon as it sees the prompt, and
// disabling echo only afterwards would leak the secret into install.sh's
// capture. Characters echo as '*' through the controlling terminal.
func readAdministratorPassword(label string) (string, error) {
	fd := int(os.Stdin.Fd())
	if !term.IsTerminal(fd) {
		return "", fmt.Errorf("stdin is not a terminal")
	}
	state, err := makePasswordRaw(fd)
	if err != nil {
		return "", err // Do not prompt on a terminal whose echo cannot be disabled.
	}
	fmt.Print(label)
	installTTYPromptAnswer("%s", label)
	echo, closeEcho := passwordTerminalWriter()
	value, readErr := readMaskedLine(os.Stdin, echo)
	closeEcho()
	restoreErr := term.Restore(fd, state)
	fmt.Println()
	if readErr != nil {
		return "", readErr
	}
	if restoreErr != nil {
		return "", restoreErr
	}
	return value, nil
}

func askAdministratorPassword(read func(string) (string, error)) (string, error) {
	for {
		first, err := read("  Password (shown as *): ")
		if err != nil {
			return "", fmt.Errorf("could not read the password privately; run the same install command again")
		}
		second, err := read("  Password again: ")
		if err != nil {
			return "", fmt.Errorf("could not read the password privately; run the same install command again")
		}
		if first != "" && first == second {
			return first, nil
		}
		fmt.Println("  Passwords did not match, or were empty. Please enter them again.")
	}
}

func checkSignersDone(dir string) bool {
	cfgPath := filepath.Join(dir, ".env.config")
	f, err := dotenv.Load(cfgPath)
	if err != nil {
		return false
	}

	// Collect signer lines — we need both existence and content for verification.
	var signerLines []string
	for _, key := range f.Keys() {
		if !strings.HasPrefix(key, trustedSignerPrefix) {
			continue
		}
		val, _ := f.Get(key)
		if val == "" {
			continue
		}
		name := strings.TrimPrefix(key, trustedSignerPrefix)
		// allowed_signers format: <principal> <key>
		signerLines = append(signerLines, fmt.Sprintf("%s %s", name, val))
	}
	if len(signerLines) == 0 {
		return false
	}

	// Key(s) exist — verify they actually work against HEAD's signature.
	// Write a temporary allowed-signers file and run git verify-commit.
	// If HEAD is unsigned (development), accept key existence alone.
	tmpDir := filepath.Join(dir, "tmp")
	_ = os.MkdirAll(tmpDir, 0755) // best-effort; the WriteFile right after surfaces any real failure
	allowedSignersPath := filepath.Join(tmpDir, "allowed-signers")
	if err := os.WriteFile(allowedSignersPath, []byte(strings.Join(signerLines, "\n")+"\n"), 0644); err != nil {
		return true // can't write temp file — don't block install
	}

	verifyCmd := exec.Command("git", "-C", dir, "-c",
		fmt.Sprintf("gpg.ssh.allowedSignersFile=%s", allowedSignersPath),
		"verify-commit", "HEAD")
	out, verifyErr := verifyCmd.CombinedOutput()
	if verifyErr != nil {
		// ACCEPTABLE-CONTRACT (STATBUS-349): producer is Git verify-commit;
		// Git offers no typed signature status, so its documented unsigned-commit
		// diagnostic is the only available distinction from an invalid signature.
		if strings.Contains(string(out), "no signature found") {
			// HEAD is unsigned (development) — can't verify key, accept existence
			return true
		}
		// Signed commit but verification failed — wrong key configured.
		// Remove the invalid key(s) so step 13 starts clean.
		fmt.Printf("  Configured signing key does not verify HEAD commit — removing invalid key(s)\n")
		for _, key := range f.Keys() {
			if strings.HasPrefix(key, trustedSignerPrefix) {
				f.Delete(key)
			}
		}
		if err := f.Save(); err != nil {
			log.Printf("Could not save .env.config after removing invalid keys: %v", err)
		}
		return false
	}
	return true
}

// verifyTrustedSignersApplied is STATBUS-468's end-state check: every signer
// in .env.config must be in the generated .env, read through the SAME reader
// the upgrader uses (upgrade.TrustedSignersFromEnv). A disagreement is
// an install failure with the exact fix, never "Added ... to .env.config"
// followed by a daemon that trusts nobody.
func verifyTrustedSignersApplied(dir string) error {
	cfg, err := dotenv.Load(filepath.Join(dir, ".env.config"))
	if err != nil {
		return fmt.Errorf("load .env.config: %w", err)
	}
	applied, err := upgrade.TrustedSignersFromEnv(dir)
	if err != nil {
		return err
	}
	have := make(map[string]string, len(applied))
	for _, s := range applied {
		have[s.Name] = s.Key
	}
	for _, key := range cfg.Keys() {
		if !strings.HasPrefix(key, trustedSignerPrefix) {
			continue
		}
		want, _ := cfg.Get(key)
		if want == "" {
			continue
		}
		if have[strings.TrimPrefix(key, trustedSignerPrefix)] != want {
			return fmt.Errorf("the trusted signer %s is in .env.config but not in the generated settings the upgrader reads (%s), so upgrades would be refused", key, errSignerNotApplied)
		}
	}
	return nil
}

// errSignerNotApplied and signerDeclinedError carry the fixed phrases
// classifyInstallFailure maps to an operator cause and remedy.
var errSignerNotApplied = errors.New("trusted signer not applied to the generated settings")

func signerDeclinedError() error {
	return errors.New("release signer approval was declined, so installation cannot continue.\n" +
		"Run the installer again when you are ready to approve one:\n    " + diskpolicy.RerunCommand())
}

// runTrustSignersStep is the step-table runner. An explicit decline stops
// the install here, as the prompt says it will; before this, a decline on a
// fresh install returned nil, the step printed DONE, and the install finished
// with no signer and a daemon that refuses every upgrade (STATBUS-468).
func runTrustSignersStep(dir string) error {
	if err := runTrustSigners(dir); err != nil {
		return err
	}
	if signerPromptDeclined {
		return signerDeclinedError()
	}
	return nil
}

func runTrustSigners(dir string) error {
	// Fresh configuration is created by the step table, after the existing-box
	// pre-dispatch trust handling. Consume the same explicit answer here once
	// configuration exists; otherwise --non-interactive would refuse despite it.
	if trustGitHubUser != "" {
		f, err := dotenv.Load(filepath.Join(dir, ".env.config"))
		if err != nil {
			return fmt.Errorf("load .env.config: %w", err)
		}
		return trustSignerNonInteractive(trustGitHubUser, f)
	}
	if nonInteractive {
		return errors.New("a trusted release signer is required before StatBus can finish installing.\n" +
			"Run the installer interactively to approve one:\n    " + diskpolicy.RerunCommand())
	}
	if signerPromptAnswered {
		if signerPromptAccepted {
			return nil
		}
		return signerDeclinedError()
	}

	cfgPath := filepath.Join(dir, ".env.config")
	f, err := dotenv.Load(cfgPath)
	if err != nil {
		return fmt.Errorf("load .env.config: %w", err)
	}

	reader := bufio.NewReader(os.Stdin)
	trustPrompt, defaultSigner := installinput.TrustQuestion()

	fmt.Println()
	fmt.Println("  " + trustPrompt)
	fmt.Println("  " + installinput.TrustExplanation)
	fmt.Println("  StatBus recommends trusting the following release signer:")
	fmt.Printf("    %s (Jorgen H. Fjeld) -- https://github.com/%s\n", defaultSigner, defaultSigner)
	installTTYPrompt("\n  %s\n  %s\n  StatBus recommends trusting the following release signer:\n    %s (Jorgen H. Fjeld) -- https://github.com/%s\n", trustPrompt, installinput.TrustExplanation, defaultSigner, defaultSigner)

	trusted, err := trustSignerInteractive(defaultSigner, f, reader)
	signerPromptAnswered = true
	if err != nil {
		log.Printf("Could not fetch the recommended signing key: %v", err)
		fmt.Println("  Run the installer again to retry: " + diskpolicy.RerunCommand())
		return nil // Non-fatal: don't block installation
	}
	if !trusted {
		signerPromptDeclined = true
		fmt.Println("  Approval declined. The installer will stop before changing signer settings.")
		return nil
	}
	signerPromptAccepted = true

	return nil
}

// The platform seam lets the unit-reconciliation regression run with a fake
// systemctl on non-Linux development hosts. Production always uses runtime.GOOS.
var installServicePlatform = runtime.GOOS

func runInstallService(dir string, finalAction *upgradeDaemonFinalAction) error {
	if installServicePlatform != "linux" {
		fmt.Println("  Skipping systemd on non-Linux")
		return nil
	}

	instance := serviceInstance(dir)
	if instance == "" {
		return fmt.Errorf("could not determine the upgrader's unit name (USER is unset)")
	}

	// The unit is installed and managed as a user-level systemd unit — no root
	// needed. The ONE implementation of unit writing/migration/enable lives in
	// upgrader.go (installUpgraderUnit); this step adds install-specific
	// behaviour around it: drift re-arm, linger, the database-route probe, and
	// the deferred start.

	// #4 unit-reconcile re-arm (plan de-risk #2): capture whether the on-disk
	// unit is about to CHANGE while the unit is already running. A rewritten
	// unit file is INERT — systemd keeps running with the old WatchdogSec/
	// TimeoutStartSec until daemon-reload + a RESTART. Enabling an already-active
	// unit does NOT restart it, so without an explicit final restart
	// a drifted-but-running box (rune's 90/infinity) would keep its stale
	// timers even after we rewrite the file to 120/120. Detect drift-on-active
	// here so we can restart only when needed (never churn a healthy,
	// already-matching unit).
	unitWasDrifted := !unitFileMatchesRepo(dir)
	unitWasActive := upgraderUnitActive(resolveUpgraderInstance())
	insideUnit := postUpgradeFixup || os.Getenv("STATBUS_POST_UPGRADE_FIXUP") == "1"
	// A migration stops the legacy unit (which may be the active one), so the
	// new unit must be started afterwards even though "the unit" was active at
	// entry. In the fixup regime the daemon's own handover starts it instead.
	migrating := legacyUpgraderUnitPresent() && !insideUnit

	// Step 8 proves containers are running, not that Caddy published its
	// database port. Probe the upgrader's own route before a start can wait for
	// systemd's timeout. The active upgrader's exit-42 handoff (fixup regime)
	// must not be blocked by a transient route outage during an in-flight
	// upgrade, so the probe is skipped there.
	if !insideUnit {
		if err := checkUpgradeDatabaseRoute(dir); err != nil {
			return err
		}
	}

	// The install holds the upgrade lock (acquireOrBypass ran before the step
	// table), so installUpgraderUnit may stop a legacy unit without acquiring
	// it again. In the fixup regime the migration is STAGED (the daemon hands
	// itself over after this install returns) — see migrateLegacyUpgraderUnit.
	if _, err := installUpgraderUnit(dir, true /* the install holds the lock */, insideUnit); err != nil {
		return err
	}

	// Re-arm the timers only at process exit. Starting or restarting here while
	// the installer holds the STATBUS-432 flock makes the daemon synchronously
	// wait on its own installer. Record the final action instead; the installer's
	// final defer submits it with --no-block after completion mutations finish.
	if unitWasDrifted && unitWasActive && !insideUnit {
		fmt.Printf("  Unit %s drifted from the repo template and was running — restart queued for install exit\n", instance)
		*finalAction = mergeUpgradeDaemonFinalAction(*finalAction, upgradeDaemonRestart)
	}

	// Enable linger so the user service runs even when not logged in.
	// This requires loginctl which is available on systemd systems.
	fmt.Println("  Enabling linger for user services")
	// STATBUS-185: warn loudly with a remedy, do NOT hard-fail. The install
	// can still complete and the box is fully operable while the operator's
	// session is up; linger is what keeps the upgrader alive AFTER
	// logout. So this is degraded-but-operable, not a wrong state — a hard
	// fail would abort an otherwise-good install over something the operator
	// can enable by hand. But it must not be silent: without linger the
	// upgrader dies at logout with no signal.
	lingerUser := os.Getenv("USER")
	if err := upgraderManager().KeepAfterLogout(lingerUser); err != nil {
		fmt.Fprintf(os.Stderr, "  WARNING: `loginctl enable-linger %s` failed: %v\n", lingerUser, err)
		fmt.Fprintf(os.Stderr, "  The install will continue, but the upgrader will NOT survive your logout — it stops when your login session ends.\n")
		fmt.Fprintf(os.Stderr, "  Remedy: run `sudo loginctl enable-linger %s` (or as root), then verify with `loginctl show-user %s -p Linger`.\n", lingerUser, lingerUser)
	}

	// Item H (plan-rc.66): step 14/14 SDNOTIFY collision. When this
	// install runs as a child of the active upgrader (Type=notify
	// unit, parent PID is the main daemon), a child start joins the
	// existing start job and waits for READY=1 from a new main PID.
	// systemctl's helper PIDs send READY=1; systemd rejects them as
	// not-main-PID; start times out at ~47s and terminates the parent.
	// Skip a child start in that case — under the STATBUS-527 rename the
	// daemon itself hands over to the new unit after this fixup returns
	// (Service.handoffToRenamedUpgraderUnit); before the rename the unit
	// declared SuccessExitStatus=42/RestartForceExitStatus=42/Restart=always
	// so the parent's exit-42 → systemd auto-restart picked up the new
	// binary. No final lifecycle action is queued by this child.
	if insideUnit {
		fmt.Printf("  %s enabled (start deferred — the running upgrader hands itself over after this install)\n", instance)
	} else if !unitWasActive || migrating {
		*finalAction = mergeUpgradeDaemonFinalAction(*finalAction, upgradeDaemonStart)
		fmt.Printf("  Upgrader start queued for install exit: %s\n", instance)
	}

	fmt.Printf("  Upgrader installed and enabled: %s\n", instance)
	return nil
}

var dispatchUpgradeDaemonFinalAction = func(dir string, action upgradeDaemonFinalAction) error {
	instance := resolveUpgraderInstance()
	if instance == "" {
		return fmt.Errorf("could not determine the upgrader's unit name for final %s (USER is unset)", action)
	}
	fmt.Printf("  Submitting final upgrader %s: %s\n", action, instance)
	// noBlock: the install still holds the upgrade lock until process exit; a
	// blocking start would deadlock against the booting daemon's bounded wait
	// on that lock (STATBUS-432).
	return submitUpgraderAction(instance, string(action), true)
}

// gitHeadInfo returns the HEAD commit SHA and ISO-8601 commit date, or empty
// strings if git is unavailable (e.g., non-git install from tarball).
func gitHeadInfo(dir string) (sha, commitDate string) {
	out, err := upgrade.RunCommandOutput(dir, "git", "rev-parse", "HEAD")
	if err != nil {
		return "", ""
	}
	sha = strings.TrimSpace(out)
	if len(sha) != 40 {
		return "", ""
	}
	out, err = upgrade.RunCommandOutput(dir, "git", "log", "-1", "--format=%cI", "HEAD")
	if err != nil {
		return sha, ""
	}
	return sha, strings.TrimSpace(out)
}

// sqlLiteral escapes a string for use as a SQL single-quoted literal.
func sqlLiteral(s string) string {
	return "'" + strings.ReplaceAll(s, "'", "''") + "'"
}

// runInstallSQL pipes a SQL statement to psql via stdin and returns the output.
// No psql-specific interpolation (no -v / :'name') — callers build the SQL
// with fmt.Sprintf + sqlLiteral. Wraps psql output into the error for debugging.
func runInstallSQL(dir, sql string) (string, error) {
	psqlPath, prefix, env, err := migrate.PsqlCommand(dir)
	if err != nil {
		return "", err
	}
	args := append(append([]string{}, prefix...), "-v", "ON_ERROR_STOP=on", "-X", "-A", "-t")
	cmd, buildErr := migrate.Command(dir, psqlPath, args...)
	if buildErr != nil {
		return "", fmt.Errorf("construct install psql command: %w", buildErr)
	}
	cmd.Env = env
	cmd.Stdin = strings.NewReader(sql)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return string(out), fmt.Errorf("%w: %s", err, strings.TrimSpace(string(out)))
	}
	return string(out), nil
}

// connectInstallDB opens a pgx connection for post-completion operations.
// Uses migrate.AdminConnStr which reads CADDY_DB_BIND_ADDRESS from .env.
func connectInstallDB(dir string) (*pgx.Conn, error) {
	connStr, err := migrate.AdminConnStr(dir)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	conn, err := pgx.Connect(ctx, connStr)
	if err != nil {
		return nil, err
	}
	// STATBUS-209 ARM B — self-exempt this session from the read-only upgrade window, exactly
	// like the pipeline's own sessions (service.go connect()) and install's own migrate
	// subprocess (migrate.psqlEnv). A CONSISTENCY fix, not doctrine widening: install can NEVER
	// coexist with a live upgrade (the flock refuses), so install's writes are never the class
	// the window blocks. Without this, a session that predates a restore's window-lift (the DB
	// default is captured at connect time; ALTER DATABASE only affects FUTURE sessions), a
	// mid-pass re-engagement, or a wrong-path dispatch can 25006 install's OWN completion INSERT
	// (install.go POST_COMPLETION_UPGRADE_ROW_INSERT_SUCCEEDS) — the rc.01 restore-broke arcs.
	if _, err := conn.Exec(ctx, "SET default_transaction_read_only = off"); err != nil {
		_ = conn.Close(ctx)
		return nil, fmt.Errorf("exempt install DB session from the read-only window: %w", err)
	}
	return conn, nil
}

// linkInstallLogWhenDatabaseAnswers links the install's log to its version's
// upgrade row once the database has its schema (after Migrations), so
// /admin/upgrades shows the log while the install is still running (ac9968).
// A database that does not answer yet leaves the log as it is; the completion
// links it.
func linkInstallLogWhenDatabaseAnswers(installDir, version string, installLog *upgrade.ProgressLog) {
	if installLog == nil {
		return
	}
	conn, err := connectInstallDB(installDir)
	if err != nil {
		fmt.Printf("  The install log is linked to its upgrade row when the database answers (not yet: %v)\n", err)
		return
	}
	defer func() { _ = conn.Close(context.Background()) }()
	linkInstallLogToRow(installDir, conn, version, installLog)
}

// linkInstallLogToRow finds or creates the upgrade row of the checked-out
// commit and links the install's log to it (upgrade.LinkInstallLog): one log
// file per row, served at /logs/<name>. It first moves logs of earlier
// releases into the maintenance folder's logs/ and links logs an interrupted install left behind.
// Best-effort: a failure is reported and the log keeps its id-0 name, which
// the next install or the upgrade service links.
func linkInstallLogToRow(installDir string, conn *pgx.Conn, version string, installLog *upgrade.ProgressLog) {
	if installLog == nil || conn == nil {
		return
	}
	ctx := context.Background()
	if _, err := upgrade.MoveRowLogs(ctx, conn, installDir); err != nil {
		fmt.Printf("  Moving upgrade logs into maintenance/logs ... failed: %v\n", err)
	}
	id, err := findOrCreateInstallRow(ctx, conn, installDir, version)
	if err != nil {
		fmt.Printf("  Linking the install log to its upgrade row ... failed: %v\n", err)
		return
	}
	if err := upgrade.LinkInstallLog(ctx, conn, installDir, id, installLog); err != nil {
		fmt.Printf("  Linking the install log to upgrade %d ... failed: %v\n", id, err)
		return
	}
	if _, err := upgrade.AdoptOrphanInstallLogs(ctx, conn, installDir, installLog.RelPath()); err != nil {
		fmt.Printf("  Linking logs of interrupted installs ... failed: %v\n", err)
	}
}

// findOrCreateInstallRow returns the id of the upgrade row of the checked-out
// commit, creating it as available when the upgrade service has not
// discovered it yet. The completion (completeInstallUpgradeRow) later records
// it completed.
func findOrCreateInstallRow(ctx context.Context, conn *pgx.Conn, installDir, version string) (int64, error) {
	sha, commitDate := gitHeadInfo(installDir)
	if sha == "" || commitDate == "" {
		return 0, fmt.Errorf("cannot identify the checked-out commit")
	}
	var id int64
	err := conn.QueryRow(ctx, `SELECT id FROM public.upgrade WHERE commit_sha = $1`, sha).Scan(&id)
	if err == nil {
		return id, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return 0, err
	}
	tx, err := conn.Begin(ctx)
	if err != nil {
		return 0, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `SELECT set_config('statbus.actor', $1, true)`, installRecordActor); err != nil {
		return 0, err
	}
	err = tx.QueryRow(ctx,
		`INSERT INTO public.upgrade (
		   commit_sha, committed_at, summary, commit_version, commit_tags,
		   release_status, docker_images_status, release_builds_status
		 ) VALUES ($1, $2::timestamptz, $3, $4, ARRAY[$4]::text[],
		           $5::release_status_type, 'ready', 'ready')
		 ON CONFLICT (commit_sha) DO NOTHING
		 RETURNING id`,
		sha, commitDate, fmt.Sprintf(installRowSummary, version), version,
		upgrade.ClassifyReleaseShape(version).ReleaseStatus()).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		err = tx.QueryRow(ctx, `SELECT id FROM public.upgrade WHERE commit_sha = $1`, sha).Scan(&id)
	}
	if err != nil {
		return 0, err
	}
	return id, tx.Commit(ctx)
}

// installRowSummary is the summary of an upgrade row ./sb install creates for
// the version it installs: provenance stored on the row.
const installRowSummary = "Installed via ./sb install (%s)"

// installActor names ./sb install in upgrade_state_log (statbus.actor) when it
// completes the installed version's row over a scheduled request it did not run.
const installActor = "./sb install (repair)"

// installRecordActor names ./sb install in upgrade_state_log when it records the
// version it installed as completed, e.g. dev's deploy completing a discovered
// ('available') row (13jcq7). Without it that change carried no actor.
const installRecordActor = "./sb install"

// completeInstallUpgradeRow creates a fresh `completed` upgrade row for the
// current SHA (idempotent INSERT ... ON CONFLICT upsert). Used on
// StateFresh/StateHalfConfigured/StateDBUnreachable/StateFreshDBIncomplete where install is the
// first actor to touch public.upgrade; the daemon has not yet authored a row.
// logRelPath is stamped on the new row (the on-disk log was created before
// the step-table but couldn't be stamped until the row exists).
//
// Under A20 capability separation, install itself NEVER authors an in_progress
// row — so the UPDATE branch that used to exist here was removed in rc.38.
// StateNothingScheduled also calls this function on a successful refresh.
//
// Guards three named invariants:
//   - A6 COMPLETION_CONN_NON_NIL — nil conn is a bug-class assert (A3's
//     post-completion defer fail-fasts first on connect failure). log.Panicf
//     so the runtime prints the stack trace; the panic handler in runInstall
//     writes install-terminal.txt.
//   - A8 GIT_HEAD_RESOLVABLE — gitHeadInfo yields a non-empty SHA inside a
//     checked-out repo.
//   - A9 POST_COMPLETION_UPGRADE_ROW_INSERT_SUCCEEDS — the fresh-install INSERT
//     creating the `completed` row succeeds when conn is live and schema is
//     migrated.
func completeInstallUpgradeRow(installDir string, conn *pgx.Conn, logRelPath string, auditLogs ...io.Writer) error {
	// A6: COMPLETION_CONN_NON_NIL — bug-class panic. A3's post-completion defer
	// returns early on connect failure so this function is reached only when
	// conn is non-nil. If a future refactor drops that guard, fail loudly.
	if conn == nil {
		log.Panicf(
			"INVARIANT COMPLETION_CONN_NON_NIL violated: completeInstallUpgradeRow called with nil conn; A3 guarantee broken in runInstall defer chain (install.go:%d, pid=%d)",
			thisLine(), os.Getpid())
	}
	ctx := context.Background()

	sha, commitDate := gitHeadInfo(installDir)
	if sha == "" || commitDate == "" {
		// A8: GIT_HEAD_RESOLVABLE
		// The installDir argument is the resolved checkout, not the caller's cwd.
		log.Printf("Could not identify installed version: sha=%q commitDate=%q installDir=%s", sha, commitDate, installDir)
		markTerminal(installDir, "GIT_HEAD_RESOLVABLE",
			fmt.Sprintf("sha=%q; commitDate=%q; installDir=%s", sha, commitDate, installDir))
		return fmt.Errorf("GIT_HEAD_RESOLVABLE: gitHeadInfo returned empty (sha=%q commitDate=%q)", sha, commitDate)
	}

	// Normal-success bookkeeping runs before runInstall's owned mutex release,
	// including StateNothingScheduled refreshes. Retirement must not depend on
	// whether this SHA's immutable terminal row makes the upsert a no-op.
	tx, err := conn.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	var auditLog io.Writer
	if len(auditLogs) > 0 {
		auditLog = auditLogs[0]
	}
	if err := rearmRankingRetiredInstallation(ctx, tx, sha, logRelPath, auditLog); err != nil {
		return fmt.Errorf("rearm ranking-retired installed version: %w", err)
	}
	// ck1crs: a scheduled request for this same version that the install did
	// not run (offline repair: the scheduled upgrade could not download, see
	// dispatchInstallStateWithLock) cannot be both installed and superseded;
	// it is one row per commit. The row ends completed, because this version is
	// installed, with its recreate request cleared. The state log records the
	// transition scheduled -> completed under ./sb install, which shows the
	// request was not run as an upgrade.
	var unrunScheduledRecreate, unrunScheduled bool
	recordActor := installRecordActor
	if err := tx.QueryRow(ctx,
		`SELECT recreate FROM public.upgrade WHERE commit_sha = $1 AND state = 'scheduled' FOR UPDATE`,
		sha).Scan(&unrunScheduledRecreate); err == nil {
		unrunScheduled = true
		recordActor = installActor
	} else if !errors.Is(err, pgx.ErrNoRows) {
		return fmt.Errorf("read scheduled request for the installed version: %w", err)
	}
	// The completion below is ./sb install's own change, so the state log names it:
	// by the actor this transaction already carries (the pinned-install re-arm names
	// itself in detail), else as ./sb install. The actor is set for this one
	// statement only and restored after it: the statements that follow keep their
	// own attribution rules.
	var priorActor string
	if err := tx.QueryRow(ctx, `SELECT COALESCE(current_setting('statbus.actor', true), '')`).Scan(&priorActor); err != nil {
		return err
	}
	if priorActor != "" && !unrunScheduled {
		recordActor = priorActor
	}
	if _, err := tx.Exec(ctx, `SELECT set_config('statbus.actor', $1, true)`, recordActor); err != nil {
		return err
	}
	var rowJSON string
	err = tx.QueryRow(ctx,
		`INSERT INTO public.upgrade (
		   commit_sha, committed_at, summary, state, completed_at,
		   commit_version, release_status, scheduled_at, started_at, from_commit_version,
		   commit_tags, has_migrations,
		   docker_images_status, release_builds_status,
		   log_relative_file_path
		 ) VALUES (
		   $1, $2::timestamptz,
		   $3, 'completed', clock_timestamp(),
		   $4, $5::release_status_type,
		   clock_timestamp(), clock_timestamp(),
		   NULL, -- the invoked target is not evidence of the previous serving app
		   ARRAY[$4]::text[], false,
		   'ready', 'ready',
		   NULLIF($6, '')
		 )
		 ON CONFLICT (commit_sha) DO UPDATE SET
		   state = 'completed',
		   completed_at = COALESCE(upgrade.completed_at, clock_timestamp()),
		   started_at = COALESCE(upgrade.started_at, clock_timestamp()),
		   -- DO NOT touch scheduled_at on this path. The
		   -- upgrade_notify_daemon_trigger fires AFTER UPDATE when
		   -- scheduled_at goes NULL → value, sending NOTIFY upgrade_apply
		   -- which the daemon picks up and treats as a fresh upgrade
		   -- request. For the install-record path we are bookkeeping
		   -- "we are already at this version" — there is no upgrade
		   -- to apply. Leaving scheduled_at unchanged means: if it was
		   -- NULL (state='available' from discovery), it stays NULL
		   -- and the trigger does NOT fire. Pre-fix: dev's deploy
		   -- triggered a no-op rc.67→rc.67 self-upgrade that wedged
		   -- the post-swap pipeline (rootcause for #55).
		   error = NULL,
		   rolled_back_at = NULL,
		   dismissed_at = NULL,
		   recreate = CASE WHEN upgrade.state = 'scheduled' THEN false ELSE upgrade.recreate END,
		   docker_images_status = 'ready',
		   release_builds_status = 'ready',
		   commit_version = COALESCE(EXCLUDED.commit_version, upgrade.commit_version),
		   log_relative_file_path = COALESCE(EXCLUDED.log_relative_file_path, upgrade.log_relative_file_path)
		 -- STATBUS-160: terminal rows still cannot be rewritten to completed.
		 -- STATBUS-442: positive ranking retirement of this exact installed SHA
		 -- is re-armed through upgrade_schedule before this ordinary upsert.
		 -- Unattributed/operator-retired terminal rows remain immutable here.
		 WHERE upgrade.state NOT IN ('completed','superseded','failed','rolled_back','skipped','dismissed')
		 RETURNING to_jsonb(upgrade.*)`,
		sha,
		commitDate,
		fmt.Sprintf(installRowSummary, version),
		version,
		upgrade.ClassifyReleaseShape(version).ReleaseStatus(),
		logRelPath).Scan(&rowJSON)
	unchanged := errors.Is(err, pgx.ErrNoRows)
	if err == nil || unchanged {
		if _, err := tx.Exec(ctx, `SELECT set_config('statbus.actor', $1, true)`, priorActor); err != nil {
			return err
		}
	}
	if err != nil && !unchanged {
		// A9: POST_COMPLETION_UPGRADE_ROW_INSERT_SUCCEEDS
		log.Printf("Could not record completed installation: %v", err)
		markTerminal(installDir, "POST_COMPLETION_UPGRADE_ROW_INSERT_SUCCEEDS",
			fmt.Sprintf("sha=%s; INSERT err=%v", sha, err))
		return fmt.Errorf("POST_COMPLETION_UPGRADE_ROW_INSERT_SUCCEEDS: %w", err)
	}
	if err := repairOvertakenCompletedAttempts(ctx, tx, installDir, sha, auditLog); err != nil {
		return fmt.Errorf("repair attributable overtaken completions after successful install: %w", err)
	}
	// STATBUS-559: a successful install of a newer release IS the fix a park
	// waits for, so it supersedes parked attempts for other commits too. A
	// parked row leaves in_progress, so chk_upgrade_parked_requires_in_progress
	// requires clearing the park marker; the state log retains old_parked_at and
	// old_recovery_parked_reason as history, and the displacement note joins the
	// retained error exactly as the claim ladder displaces a park (STATBUS-159).
	// Unparked attempts keep their error untouched.
	retired, err := tx.Exec(ctx, `UPDATE public.upgrade
		SET state = 'superseded',
		    superseded_at = clock_timestamp(),
		    error = CASE WHEN recovery_parked_at IS NOT NULL
		                 THEN COALESCE(error, '') || $2
		                 ELSE error END,
		    recovery_parked_at = NULL,
		    recovery_parked_reason = NULL
		WHERE state = 'in_progress' AND commit_sha <> $1`, sha,
		fmt.Sprintf(" — superseded by the successful install of %s", version))
	if err != nil {
		return fmt.Errorf("retire interrupted attempts after successful install: %w", err)
	}
	// ck1crs: a successful ./sb install is the operator's repair of this box in
	// its current state. An upgrade still scheduled from before it (the install
	// could not run it, e.g. without internet) is superseded and says so, so it
	// never starts later by itself; the operator schedules it again if wanted.
	supersededScheduled, err := tx.Exec(ctx, `UPDATE public.upgrade
		SET state = 'superseded',
		    superseded_at = clock_timestamp(),
		    error = $2
		WHERE state = 'scheduled' AND commit_sha <> $1`, sha,
		fmt.Sprintf("Not started: superseded by the install of %s that ran while it waited. Schedule it again to run it.", version))
	if err != nil {
		return fmt.Errorf("supersede scheduled upgrades after successful install: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return err
	}
	if retired.RowsAffected() > 0 {
		fmt.Printf("  Superseded %d interrupted upgrade attempt(s) after successful install\n", retired.RowsAffected())
	}
	if unrunScheduled {
		what := "scheduled upgrade"
		if unrunScheduledRecreate {
			what = "scheduled recreate"
		}
		fmt.Printf("  The %s of %s was not run: this install repaired the installation as it is. Schedule it again to run it.\n", what, version)
	}
	if supersededScheduled.RowsAffected() > 0 {
		fmt.Printf("  Superseded %d scheduled upgrade(s) this install did not run; schedule again to run one\n", supersededScheduled.RowsAffected())
	}
	if unchanged {
		fmt.Printf("  Installed version %s already recorded in upgrade table (no change)\n", version)
	} else {
		fmt.Printf("  Recorded installed version %s in upgrade table\n", version)
	}
	return nil
}

// rearmRankingRetiredInstallation is authority only for a successful install's
// exact SHA. A retained ranking invocation must be the latest transition from a
// never-attempted available row. Missing history, direct operator retirement and
// attempted terminal rows are not evidence. The existing row lock and audited
// schedule transition suffice, with no terminal-trigger exception.
func rearmRankingRetiredInstallation(ctx context.Context, tx pgx.Tx, sha, logRelPath string, auditLog io.Writer) error {
	if logRelPath == "" || auditLog == nil || auditLog == io.Discard {
		return nil // no attributable successful installation
	}
	var id int
	// Acquire the exact row before reading retirement history. At READ COMMITTED,
	// a waiter must use a fresh statement snapshot after an operator commits.
	if err := tx.QueryRow(ctx, `SELECT id FROM public.upgrade WHERE commit_sha=$1 FOR UPDATE`, sha).Scan(&id); errors.Is(err, pgx.ErrNoRows) {
		return nil
	} else if err != nil {
		return err
	}
	var eventID int64
	err := tx.QueryRow(ctx, `SELECT u.id, retirement.id
	 FROM public.upgrade AS u
	 JOIN LATERAL (SELECT l.* FROM public.upgrade_state_log AS l
	   WHERE l.upgrade_id=u.id ORDER BY l.id DESC LIMIT 1 FOR SHARE) AS retirement ON true
	 WHERE u.commit_sha=$1 AND u.state='superseded'
	   AND u.scheduled_at IS NULL AND u.started_at IS NULL AND u.completed_at IS NULL
	   AND u.backup_path IS NULL AND u.claim_token IS NULL AND u.error IS NULL
	   AND u.recovery_attempts=0
	   AND retirement.old_error IS NULL AND retirement.old_backup_path IS NULL
	   AND retirement.old_log_relative_file_path IS NULL AND retirement.old_recovery_attempts=0
	   AND retirement.old_state='available' AND retirement.new_state='superseded'
	   AND retirement.old_parked_at IS NULL AND retirement.new_parked_at IS NULL
	   AND (starts_with(regexp_replace(trim(retirement.query), '[[:space:]]+', ' ', 'g'),
	          'CALL public.upgrade_supersede_older(')
	     OR starts_with(regexp_replace(trim(retirement.query), '[[:space:]]+', ' ', 'g'),
	          'SELECT schedule_result, upgrade_id, landed_state, superseded_count FROM public.upgrade_schedule('))
	`, sha).Scan(&id, &eventID)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	if _, err := fmt.Fprintf(auditLog, "  Re-arming ranking-retired installed row %d (%s): retirement_event=%d, install_log=%s\n", id, sha, eventID, logRelPath); err != nil {
		return fmt.Errorf("record ranking retirement attribution: %w", err)
	}
	// The actor labels both re-arming and completion in the existing state log.
	// A scheduling operator may have caused ranking retirement of OTHER rows,
	// so actor presence is not grounds to misclassify that as direct retirement.
	if _, err := tx.Exec(ctx, `SELECT set_config('statbus.actor', $1, true)`,
		fmt.Sprintf("successful pinned install: sha=%s log=%s ranking-retired-row=%d", sha, logRelPath, id)); err != nil {
		return err
	}
	// The install records an outcome, so it re-arms the row to 'available' and
	// the completion upsert below sets completed_at. scheduled_at is a request
	// for the daemon to run a version (see its column comment), and nobody is
	// requesting anything here. The state log records both transitions under the
	// actor set above. The positive retirement evidence read under the row lock
	// is the whole authority, so the ordinary obsolete-pending trigger may still
	// decline (it re-supersedes a row a newer completed release outranks); that
	// is then reported, not forced.
	var landed string
	if err := tx.QueryRow(ctx, `UPDATE public.upgrade
		SET state='available', superseded_at=NULL
		WHERE id=$1 AND state='superseded'
		RETURNING state::text`, id).Scan(&landed); err != nil {
		return fmt.Errorf("re-arm ranking-retired installed row %d: %w", id, err)
	}
	if landed != "available" {
		return fmt.Errorf("ranking-retired installed row %d could not be re-armed: landed in %s", id, landed)
	}
	return nil
}

// stampInstallInvocationTracking records the latest install invocation in
// public.system_info. Mirrors the support.go install_last_error* upsert pattern.
// Called on successful install completion (all states). Best-effort: failures
// here only affect the admin UI banner freshness — the install itself succeeded.
// Also clears install_last_error / install_last_error_at / install_last_bundle_path
// so a previously-failed install stops showing a stale error banner after a
// successful re-run.
// STATBUS-308: the same upsert also refreshes the unit-floor keys, so a box that
// was just repaired reports healthy IMMEDIATELY rather than at the service's next
// poll. Install is the repair verb, so install finishing is exactly the moment
// the admin UI's warning should clear.
//
// The interval passed is the service's default poll cadence — install does not
// run the ticker, but the reader needs a yardstick to judge staleness against,
// and writing one keeps the key populated on a box that has never yet ticked.
func stampInstallInvocationTracking(conn *pgx.Conn, logRelPath, installDir string) {
	if conn == nil {
		return
	}
	defer upgrade.StampUnitFloor(context.Background(), conn, installDir, upgrade.DefaultPollInterval)
	_, err := conn.Exec(context.Background(),
		`INSERT INTO public.system_info (key, value) VALUES
		     ('install_last_log_relative_file_path', $1),
		     ('install_last_at', clock_timestamp()::text),
		     ('install_last_error', ''),
		     ('install_last_error_at', ''),
		     ('install_last_bundle_path', '')
		 ON CONFLICT (key) DO UPDATE SET
		     value = EXCLUDED.value,
		     updated_at = clock_timestamp()`,
		logRelPath)
	if err != nil {
		log.Printf(
			"stampInstallInvocationTracking: upsert failed (non-fatal): %v (install.go:%d, pid=%d)",
			err, thisLine(), os.Getpid())
	}
}

// runInstallRetention runs the upgrade retention policy after a successful
// install. This ensures the step-table path (used by cloud.sh) triggers the
// same retention as the service's executeUpgrade path. Errors are logged and
// swallowed — retention is opportunistic, not a hard install dependency.
// Log lines are named under the class invariant OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED
// so the support bundle has a greppable anchor for SSB triage.
func runInstallRetention(conn *pgx.Conn, rowID int64) {
	if conn == nil {
		// A12: OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED (retention-no-conn)
		log.Printf(
			"INVARIANT OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED violated (A12 — retention-no-conn): conn==nil; skip (install.go:%d, pid=%d)",
			thisLine(), os.Getpid())
		return
	}
	// upgrade_retention_apply(scope, installed_id, INOUT p_deleted)
	// Pass NULL for installed_id when rowID is 0 (fresh install with no row).
	var installedID *int64
	if rowID > 0 {
		installedID = &rowID
	}
	var deleted int
	err := conn.QueryRow(context.Background(),
		"CALL public.upgrade_retention_apply($1, $2, 0)",
		"all", installedID).Scan(&deleted)
	if err != nil {
		// A13: OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED (retention-sql)
		log.Printf(
			"INVARIANT OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED violated (A13 — retention-sql): CALL upgrade_retention_apply err=%v (install.go:%d, pid=%d)",
			err, thisLine(), os.Getpid())
		return
	}
	if deleted > 0 {
		fmt.Printf("  Retention: purged %d old upgrade rows\n", deleted)
	}
}

// runInstallSupersede marks older upgrade rows as superseded after a
// successful install. Calls the shared SQL procedure so both install
// and service paths use the same logic. Best-effort — errors are named
// breadcrumbs under OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED so the
// support bundle retains a greppable anchor.
func runInstallSupersede(conn *pgx.Conn, dir string) {
	if conn == nil {
		// Sub-index reuses A12 class (no dedicated sub-idx; same no-conn shape).
		log.Printf(
			"INVARIANT OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED violated (A12 — supersede-no-conn): conn==nil; skip (install.go:%d, pid=%d)",
			thisLine(), os.Getpid())
		return
	}
	sha, _ := gitHeadInfo(dir)
	if sha == "" {
		return
	}
	var superseded int
	err := conn.QueryRow(context.Background(),
		"CALL public.upgrade_supersede_older($1, 0)",
		sha).Scan(&superseded)
	if err != nil {
		// A14: OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED (supersede-sql)
		log.Printf(
			"INVARIANT OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED violated (A14 — supersede-sql): CALL upgrade_supersede_older err=%v; rowsAffected=%d (install.go:%d, pid=%d)",
			err, superseded, thisLine(), os.Getpid())
		return
	}
	if superseded > 0 {
		fmt.Printf("  Superseded %d older release(s)\n", superseded)
	}

	// Also supersede older completed prereleases in the same version family.
	// Safe no-op for non-prereleases.
	var supersededPrereleases int
	err = conn.QueryRow(context.Background(),
		"CALL public.upgrade_supersede_completed_prereleases($1, 0)",
		sha).Scan(&supersededPrereleases)
	if err != nil {
		// A16: OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED (prerelease-sql)
		log.Printf(
			"INVARIANT OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED violated (A16 — prerelease-sql): CALL upgrade_supersede_completed_prereleases err=%v (install.go:%d, pid=%d)",
			err, thisLine(), os.Getpid())
		return
	}
	if supersededPrereleases > 0 {
		fmt.Printf("  Superseded %d completed prerelease(s) in same family\n", supersededPrereleases)
	}
}

// runInstallCallback executes the UPGRADE_CALLBACK shell command from .env
// after a successful install. Mirrors the service's runUpgradeCallback.
// Best-effort — errors are logged and swallowed.
func runInstallCallback(dir string) {
	envPath := filepath.Join(dir, ".env")
	f, err := dotenv.Load(envPath)
	if err != nil {
		// No .env → no callback configured; not an error on fresh installs.
		return
	}

	callback, ok := f.Get("UPGRADE_CALLBACK")
	if !ok || callback == "" {
		return
	}

	hostname, _ := os.Hostname()
	statbusURL, _ := f.Get("STATBUS_URL")

	fmt.Printf("  Running upgrade callback...\n")

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "sh", "-c", callback)
	cmd.Dir = dir
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	cmd.Env = append(os.Environ(),
		"STATBUS_EVENT=install_completed", // STATBUS-137: name the event (was firing blank)
		"STATBUS_VERSION="+version,
		"STATBUS_SERVER="+hostname,
		"STATBUS_URL="+statbusURL,
	)

	if err := cmd.Run(); err != nil {
		if ctx.Err() == context.DeadlineExceeded {
			fmt.Printf("  Upgrade callback timed out after 30s\n")
		} else {
			fmt.Printf("  Upgrade callback failed: %v\n", err)
		}
		return
	}
	fmt.Printf("  Upgrade callback completed successfully\n")
}

// ── Helpers ──

func checkPrerequisites() error {
	if _, err := exec.LookPath("docker"); err != nil {
		return fmt.Errorf("docker is required but not found — install from https://docs.docker.com/engine/install/")
	}
	if err := runCmd("docker", "compose", "version"); err != nil {
		return fmt.Errorf("docker compose is required — install the compose plugin: https://docs.docker.com/compose/install/")
	}
	if _, err := exec.LookPath("git"); err != nil {
		return fmt.Errorf("git is required but not found. Install with: sudo apt install git")
	}
	return nil
}

func prompt(label, defaultVal string) string {
	shown := installinput.PromptLine(label, defaultVal)
	fmt.Print(shown)
	installTTYPromptAnswer("%s", shown)
	reader := bufio.NewReader(os.Stdin)
	line, _ := reader.ReadString('\n')
	line = strings.TrimSpace(line)
	if line == "" {
		return defaultVal
	}
	return line
}

// serviceFailureWithJournal adds the unit's last journal lines, read
// through this host's UpgraderManager, to a failed lifecycle action.
func serviceFailureWithJournal(action, instance string, cause error) error {
	out, err := upgraderManager().Journal(instance, 40)
	if err != nil {
		return fmt.Errorf("%s: %w; reading its journal failed: %v", action, cause, err)
	}
	return fmt.Errorf("%s: %w\nJournal tail for %s:\n%s", action, cause, instance, out)
}

func runCmd(name string, args ...string) error {
	cmd, err := commandContextDir(context.Background(), "", name, args...)
	if err != nil {
		return err
	}
	return runInstallCommandWithDiagnostic(cmd)
}

func runCmdDir(dir, name string, args ...string) error {
	cmd, err := commandContextDir(context.Background(), dir, name, args...)
	if err != nil {
		return err
	}
	return runInstallCommandWithDiagnostic(cmd)
}

func composeCommand(dir string, args ...string) (*exec.Cmd, error) {
	return commandContextDir(context.Background(), dir, "docker", append([]string{"compose"}, args...)...)
}

func commandContextDir(ctx context.Context, dir string, name string, args ...string) (*exec.Cmd, error) {
	if name == "docker" {
		return compose.DockerCommandContext(ctx, dir, args...)
	}
	var cmd *exec.Cmd
	switch name {
	case "git":
		cmd = exec.CommandContext(ctx, "git", args...)
	default:
		if filepath.Base(name) != "sb" {
			return nil, fmt.Errorf("unsupported command executable %q", name)
		}
		cmd = exec.CommandContext(ctx, "./sb", args...)
	}
	cmd.Dir = dir
	return cmd, nil
}

// runCmdDirTimeout is runCmdDir with a hard deadline. For steps that are
// DB-size-scaled and must not hang an unattended recovery forever — e.g.
// the crash-recovery boot-migrate (STATBUS-012), bounded by the shared
// upgrade.MigrateUpTimeout so it cannot drift from the service-path sites.
func runCmdDirTimeout(dir string, timeout time.Duration, name string, args ...string) error {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd, buildErr := commandContextDir(ctx, dir, name, args...)
	if buildErr != nil {
		return buildErr
	}
	var err error
	if name == "git" {
		err = runInstallCommandWithDiagnostic(cmd)
	} else {
		cmd.Stdout = os.Stdout
		cmd.Stderr = os.Stderr
		err = cmd.Run()
	}
	if ctx.Err() == context.DeadlineExceeded {
		return fmt.Errorf("%s %s timed out after %s", name, strings.Join(args, " "), timeout)
	}
	return err
}

func copyFile(src, dst string) error {
	data, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	return os.WriteFile(dst, data, 0755)
}

// migrateConfigPaths rewrites devops/ → ops/ paths in .env.config.
// Idempotent — only changes values that still use the old prefix.
func migrateConfigPaths(dir string) {
	cfgPath := filepath.Join(dir, ".env.config")
	f, err := dotenv.Load(cfgPath)
	if err != nil {
		return
	}
	changed := false
	for _, key := range f.Keys() {
		val, _ := f.Get(key)
		if strings.Contains(val, "./devops/") {
			f.Set(key, strings.ReplaceAll(val, "./devops/", "./ops/"))
			changed = true
		}
	}
	if changed {
		if err := f.Save(); err != nil {
			log.Printf("Could not migrate .env.config paths: %v", err)
		} else {
			fmt.Println("  Migrated .env.config: devops/ → ops/")
		}
	}
}

// logInstallState prints the state classification produced by install.Detect.
// Dispatch policy lives in runInstall; this function is print-only.
//
// projDir is passed in so the StateNothingScheduled branch can probe
// for DB-vs-disk migration drift (best-effort; failure stays quiet so
// a DB blip never breaks the install output).
func logInstallState(projDir string, state install.State, detail *install.Detail, adoptedUpgradeLock bool) {
	switch state {
	case install.StateFresh:
		fmt.Println("Preparing a new StatBus installation.")
	case install.StateLiveUpgrade:
		if detail.Flag != nil && detail.Flag.Holder == upgrade.HolderInstall {
			fmt.Println(upgrade.LiveInstallHolderRefusal(detail.Flag).Error())
		} else {
			fmt.Println("An upgrade is already running. Wait for it to finish, then retry if needed.")
		}
	case install.StateCrashedUpgrade:
		switch {
		case detail.Flag != nil && detail.Flag.Holder == upgrade.HolderInstall && detail.Flag.Trigger != "restart":
			// An interrupted install's own marker; recovery says what it does
			// with it ("The previous install was interrupted; continuing it.").
		case adoptedUpgradeLock:
			fmt.Println("Continuing the upgrade on the new binary after the planned handoff.")
		default:
			fmt.Println("The previous upgrade stopped unexpectedly. Recovery will run now.")
		}
	case install.StateHalfConfigured:
		fmt.Println("Installation settings are incomplete. Repair will run now.")
	case install.StateDBUnreachable:
		fmt.Println("The database is not available. Repair will run now.")
	case install.StateFreshDBIncomplete:
		fmt.Println("The database exists but setup stopped before it was finished. Continuing where it stopped.")
	case install.StateLegacyNoUpgradeTable:
		fmt.Println("This installation is too old for automatic repair. Follow the documented manual upgrade path.")
	case install.StateScheduledUpgrade:
		fmt.Println("A scheduled upgrade is ready and will run now.")
	case install.StateRestoreReattemptable:
		fmt.Println("A previous database restore did not finish. It will be retried now.")
	case install.StateNothingScheduled:
		fmt.Println("Checking the existing installation.")
		// Surface DB-vs-disk migration drift so the operator knows
		// whether the step-table will actually apply migrations.
		// Pre-fix the diagnostic said "no upgrade scheduled" while
		// the step-table silently applied N pending migrations —
		// functionally correct but misleading. Best-effort probe:
		// both helpers return "" on error, so a DB blip just
		// elides this line rather than failing the install.
		live := install.LiveMaxMigrationVersion(projDir)
		onDisk := install.OnDiskMaxMigrationVersion(projDir)
		switch {
		case live == "" || onDisk == "":
			// Couldn't probe one side; stay quiet rather than
			// surface a confusing partial diagnostic.
		case live == onDisk:
			fmt.Println("  The database is up to date.")
		case live < onDisk:
			fmt.Println("  Database updates will be applied.")
		default: // live > onDisk
			fmt.Println("  The database and installed program differ. Repair will reconcile them.")
		}
	}
	fmt.Println()
}

// Runtime invariant registration — every guard site in this file declares
// its triad (ExpectedToHold / WhyExpected / ViolationShape / TranscriptFormat)
// so the support-bundle `invariants` section and the plan ↔ code ↔ bundle
// coupling stays authoritative. TestEveryInvariantHasTriadDocumented gates
// this on every build.
func init() {
	invariants.Register(invariants.Invariant{
		Name:             "POST_COMPLETION_DB_REACHABLE_AFTER_STEP_TABLE",
		Class:            invariants.FailFast,
		SourceLocation:   "cli/cmd/install.go:runInstall (post-completion defer)",
		ExpectedToHold:   "pgx.Connect to the admin DSN succeeds in the post-completion defer when the step-table (including the Services step) completed without error.",
		WhyExpected:      "Successful step-table completion requires a healthy DB — the Services and Migrations steps both exercise it moments earlier. A fresh pgx.Connect failing here means the DB went away in the narrow window after step-table success.",
		ViolationShape:   "pgx.Connect returns a non-nil error in the runInstall post-completion defer, on a path where installErr == nil (primary install succeeded).",
		TranscriptFormat: "INVARIANT POST_COMPLETION_DB_REACHABLE_AFTER_STEP_TABLE violated: pgx.Connect failed after healthy step-table: <err>",
	})
	invariants.Register(invariants.Invariant{
		Name:             "COMPLETION_CONN_NON_NIL",
		Class:            invariants.PanicRegression,
		SourceLocation:   "cli/cmd/install.go:completeInstallUpgradeRow",
		ExpectedToHold:   "completeInstallUpgradeRow is never called with a nil *pgx.Conn — A3 fail-fast in the runInstall defer guarantees the connect succeeded on the success path.",
		WhyExpected:      "The runInstall defer only calls completeInstallUpgradeRow when installErr == nil and (implicitly) after the A3 guard has returned early on connect failure. If this branch fires, the defer chain has drifted and quiet corruption is likely.",
		ViolationShape:   "conn == nil on entry to completeInstallUpgradeRow — a refactor of runInstall's defer chain has broken the A3 guarantee.",
		TranscriptFormat: "INVARIANT COMPLETION_CONN_NON_NIL violated: completeInstallUpgradeRow called with nil conn; A3 guarantee broken in runInstall defer chain",
	})
	invariants.Register(invariants.Invariant{
		Name:             "GIT_HEAD_RESOLVABLE",
		Class:            invariants.FailFast,
		SourceLocation:   "cli/cmd/install.go:completeInstallUpgradeRow",
		ExpectedToHold:   "gitHeadInfo(installDir) returns non-empty sha and commitDate during the post-completion path.",
		WhyExpected:      "./sb install operates from inside a git clone (the Repository step ran earlier); HEAD is the commit just installed. Empty fields mean .git was removed mid-install or we're in the wrong directory — neither is recoverable.",
		ViolationShape:   "gitHeadInfo returns sha=\"\" or commitDate=\"\" inside completeInstallUpgradeRow.",
		TranscriptFormat: "INVARIANT GIT_HEAD_RESOLVABLE violated: gitHeadInfo returned sha=<sha> commitDate=<date>; cwd=<cwd>",
	})
	invariants.Register(invariants.Invariant{
		Name:             "POST_COMPLETION_UPGRADE_ROW_INSERT_SUCCEEDS",
		Class:            invariants.FailFast,
		SourceLocation:   "cli/cmd/install.go:completeInstallUpgradeRow",
		ExpectedToHold:   "The INSERT/upsert recording the completed upgrade row for this SHA succeeds when no prior row existed (fresh-install path, rowID == 0).",
		WhyExpected:      "A3 just guaranteed the DB is reachable, gitHeadInfo (A8) yielded real values, and this is an idempotent INSERT ... ON CONFLICT upsert. Failure means the DB dropped between A3 and this call or a schema drift broke the INSERT.",
		ViolationShape:   "pgx.Exec returns a non-nil error for the fresh-install INSERT INTO public.upgrade (...) VALUES (...) ON CONFLICT (commit_sha) DO UPDATE SET ...",
		TranscriptFormat: "INVARIANT POST_COMPLETION_UPGRADE_ROW_INSERT_SUCCEEDS violated: could not record completed upgrade row for sha=<sha>: <err>",
	})
	invariants.Register(invariants.Invariant{
		Name:             "OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED",
		Class:            invariants.LogOnly,
		SourceLocation:   "cli/cmd/install.go:runInstallRetention/runInstallSupersede/acquireOrBypass",
		ExpectedToHold:   "Post-success cleanup calls (retention purge, supersede older rows, prerelease supersede, unexpected-bypass audit) succeed, but their failure never aborts the install.",
		WhyExpected:      "These are housekeeping operations whose failure is tolerable — the primary install already succeeded; stale rows accumulate but do not break future installs. A4's A1 auto-heal is the backstop.",
		ViolationShape:   "conn==nil, or CALL upgrade_retention_apply / upgrade_supersede_older / upgrade_supersede_completed_prereleases returns err, or --post-upgrade-fixup hand-passed with no STATBUS_POST_UPGRADE_FIXUP env signature and no on-disk flag (A17 — genuine misuse only; the legitimate post-completion fixup carries the env signature and is expected, not audited). Each sub-site prints a named log line with sub-index (A12/A13/A14/A16/A17).",
		TranscriptFormat: "INVARIANT OPPORTUNISTIC_CLEANUP_BEST_EFFORT_LOGGED violated (A<sub> — <subsite>): <observed>; proceeding",
	})
	invariants.Register(invariants.Invariant{
		Name:             "install_failed_no_row",
		Class:            invariants.LogOnly,
		SourceLocation:   "cli/cmd/install.go:reportInstallFailure",
		ExpectedToHold:   "Every failed install leaves exactly one greppable classification-only breadcrumb in the install diagnostics log, including failures before the step-table or progress log exists.",
		WhyExpected:      "reportInstallFailure is the single command boundary for every non-nil runInstall result. It writes the private record before rendering the plain operator recovery outcome, and excludes raw errors and command arguments so credential safety is fail-closed.",
		ViolationShape:   "reportInstallFailure receives a non-nil error and appends one install_failed_no_row record through installDiagnostic, classified as preflight, state-refusal, or step.",
		TranscriptFormat: "install_failed_no_row: class=<class>",
	})
	invariants.Register(invariants.Invariant{
		Name:             "NOTIFY_UPGRADE_CHECK_BEST_EFFORT_LOGGED",
		Class:            invariants.LogOnly,
		SourceLocation:   "cli/cmd/install.go:runInstall (post-completion defer, NothingScheduled arm)",
		ExpectedToHold:   "After a successful install on StateNothingScheduled, NOTIFY upgrade_check reaches the discovery daemon on the open pgx connection so the daemon materializes the current commit_sha row on its next tick without waiting for the periodic interval.",
		WhyExpected:      "The pgx connection was just used successfully for post-completion ops (A3 guards that connect succeeded); no hang-up is expected in the few microseconds between ops. NOTIFY is a single async send. The periodic discovery tick guarantees eventual recovery if the send fails transiently.",
		ViolationShape:   "conn.Exec(ctx, \"NOTIFY upgrade_check\") returns a non-nil error after the step-table completed healthily.",
		TranscriptFormat: "INVARIANT NOTIFY_UPGRADE_CHECK_BEST_EFFORT_LOGGED violated (audit-only): NOTIFY upgrade_check failed post-install: <err> — next daemon tick will recover",
	})
}

// restoreSettingsBeforeDetect regenerates the generated .env when the operator
// files exist but .env does not, so Detect can read the database route and
// classify the box by its real state.
//
// Settings writes .env.credentials before .env; a refused TLS path, a
// misplaced secret or an interrupted first run stops it in between. Without
// .env the database probe has no route and its failure proves nothing, so
// install refused itself on every rerun ("could not be determined safely",
// rc.15 arc run 36442434055). A missing .env is not evidence of an unfinished
// database either: an established box can lose only .env. So the route is
// restored first and Detect then decides from the database, exactly as for
// any other configured box (review tmp/review-detect-env.md, finding 1).
//
// Regeneration is the Settings step itself (runGenerateEnv), so the later
// Settings step, now seen as done, loses nothing. It is serialised with every
// other install and upgrade through the install mutex, claimed fresh-only: an
// existing marker (a live holder, or a stale one awaiting crash recovery)
// means this run does not restore, and Detect classifies the marker as usual.
// The mutex is released before Detect so the probe never sees our own marker;
// the step table re-acquires it (review tmp/review-detect-env-2.md, finding 2).
//
// The later "Apply config changes" step compares .env against a snapshot taken
// at step-table start. After a restore that snapshot is the restored file, not
// what running containers were started with, so settingsRestoredBeforeDetect
// makes that step recreate every running service (finding 1).
func restoreSettingsBeforeDetect(installDir string) error {
	if _, err := os.Stat(filepath.Join(installDir, ".env")); err == nil || !os.IsNotExist(err) {
		return nil
	}
	for _, name := range []string{".env.config", ".env.credentials"} {
		if _, err := os.Stat(filepath.Join(installDir, name)); err != nil {
			return nil
		}
	}
	invokedBy := "operator"
	if u := os.Getenv("USER"); u != "" {
		invokedBy = "operator:" + u
	}
	lock, err := upgrade.AcquireFreshInstallFlag(installDir, invokedBy)
	if err != nil {
		// Another actor holds or left the marker. Detect classifies it.
		installDiagnostic(installDir, "Settings restore skipped: install mutex not free: %v", err)
		return nil
	}
	defer upgrade.ReleaseInstallFlag(lock)
	if _, err := os.Stat(filepath.Join(installDir, ".env")); err == nil {
		return nil // restored by the actor that held the mutex before us
	}
	fmt.Println("Restoring generated settings before checking the installation.")
	if err := restoreGeneratedSettings(installDir); err != nil {
		installDiagnostic(installDir, "Settings could not be restored before detection: %v", err)
		// The same classified cause/fix lines a failed Settings step prints;
		// install.sh shows only allowlisted sentences, never the raw error.
		if cause, fix := classifyInstallFailure("Settings", err); cause != "" {
			fmt.Println("INSTALL_CAUSE: " + cause)
			if fix != "" {
				fmt.Println("INSTALL_FIX: " + fix)
			}
		}
		return &installPreflightRefusalError{err: fmt.Errorf("the settings could not be restored: %v. The database and services were not touched. Correct the settings, then run: %s", err, diskpolicy.RerunCommand())}
	}
	settingsRestoredBeforeDetect = true
	return nil
}

// restartsAfterSettingsRestore is what "Apply config changes" applies on a
// running box whose .env was regenerated before the step-table snapshot. No
// diff can say what the running containers were started with, so every
// service is recreated (the same compose action a changed key triggers) and
// the upgrader restarts after the step table.
func restartsAfterSettingsRestore() map[config.RestartClass]bool {
	return map[config.RestartClass]bool{
		config.RestartDB: true, config.RestartRest: true, config.RestartWorker: true,
		config.RestartApp: true, config.RestartProxyRestart: true, config.RestartUpgradeDaemon: true,
	}
}

// installVisitOrigins names the origins the completion banner offers, read from
// the generated .env that the proxy binds to (STATBUS-469). Standalone serves
// its public HTTPS name itself, and a private slot is reached through the host
// proxy's portless HTTPS name; neither shows a port. Development serves on its
// slot ports only, so both the plain and the TLS origin carry their port.
func installVisitOrigins(installDir string) []string {
	f, err := dotenv.Load(filepath.Join(installDir, ".env"))
	if err != nil {
		return nil
	}
	domain, ok := f.Get("SITE_DOMAIN")
	if !ok || domain == "" {
		return nil
	}
	mode, _ := f.Get("CADDY_DEPLOYMENT_MODE")
	if mode != "development" {
		return []string{"https://" + domain}
	}
	httpPort, _ := f.Get("CADDY_HTTP_PORT")
	httpsPort, _ := f.Get("CADDY_HTTPS_PORT")
	return []string{
		fmt.Sprintf("http://%s:%s", domain, httpPort),
		fmt.Sprintf("https://%s:%s", domain, httpsPort),
	}
}
