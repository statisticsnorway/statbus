package upgrade

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

// fakeApplyRuntime answers Apply with a fixed error and records each Desired.
type fakeApplyRuntime struct {
	Runtime
	err   error
	calls []Desired
}

func (f *fakeApplyRuntime) Apply(_ context.Context, desired Desired) error {
	f.calls = append(f.calls, desired)
	return f.err
}

// TestUnwrapApplyErrorReturnsTheSameValue: callers that held the stop or
// verify error directly before Apply existed hold the identical value now.
func TestUnwrapApplyErrorReturnsTheSameValue(t *testing.T) {
	stopErr := errors.New("exit status 1")
	verifyErr := errors.New("services still running after 30s: db (running)")
	other := errors.New("not an apply error")
	cases := []struct {
		name string
		in   error
		want error
	}{
		{"nil", nil, nil},
		{"stop stage", &applyError{stage: applyStageStop, err: stopErr}, stopErr},
		{"verify stage", &applyError{stage: applyStageVerify, err: verifyErr}, verifyErr},
		{"other error", other, other},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := unwrapApplyError(c.in); got != c.want {
				t.Fatalf("unwrapApplyError = %v, want %v", got, c.want)
			}
		})
	}
	if (&applyError{stage: applyStageVerify, err: verifyErr}).Error() != verifyErr.Error() {
		t.Fatal("applyError text differs from the underlying error's")
	}
}

// TestStopAndVerifyRecoveryClientsThroughApply: the recovery containment asks
// Apply to stop and verify the source client services within the pre-restore
// budget, and returns and logs exactly what the stop or verify returned.
func TestStopAndVerifyRecoveryClientsThroughApply(t *testing.T) {
	stopErr := errors.New("exit status 1")
	verifyErr := errors.New("services still running after 30s: app (running)")
	cases := []struct {
		name     string
		applyErr error
		wantErr  error
		wantLine string
	}{
		{"stopped and verified", nil, nil, "Containing application clients with docker compose stop ... stopped and verified"},
		{"stop failed", &applyError{stage: applyStageStop, err: stopErr}, stopErr,
			"Containing application clients with docker compose stop ... failed or unverified: exit status 1"},
		{"verify failed", &applyError{stage: applyStageVerify, err: verifyErr}, verifyErr,
			"Containing application clients with docker compose stop ... failed or unverified: services still running after 30s: app (running)"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			projDir := t.TempDir()
			if err := os.MkdirAll(filepath.Join(projDir, "tmp", "upgrade-logs"), 0o755); err != nil {
				t.Fatal(err)
			}
			progress := NewUpgradeLog(projDir, 3, "v0.0.0-rc.test", time.Date(2026, 12, 2, 0, 0, 0, 0, time.UTC))
			rt := &fakeApplyRuntime{err: c.applyErr}
			d := &Service{projDir: projDir, rt: rt}
			if got := d.stopAndVerifyRecoveryClients(progress); got != c.wantErr {
				t.Fatalf("stopAndVerifyRecoveryClients = %v, want %v", got, c.wantErr)
			}
			want := []Desired{{Stop: sourceServingClientServices, VerifyStoppedWithin: preRestoreStopVerifyBudget}}
			if !reflect.DeepEqual(rt.calls, want) {
				t.Fatalf("Apply calls = %+v, want %+v", rt.calls, want)
			}
			logText, err := os.ReadFile(filepath.Join(projDir, "tmp", "upgrade-logs", progress.RelPath()))
			if err != nil {
				t.Fatal(err)
			}
			if !strings.Contains(string(logText), c.wantLine) {
				t.Fatalf("progress log lacks %q:\n%s", c.wantLine, logText)
			}
		})
	}
}

// TestComposeUpArgsMatchTheOldCallSites: each routed compose up builds the
// argv its call site wrote out before Apply existed.
func TestComposeUpArgsMatchTheOldCallSites(t *testing.T) {
	cases := []struct {
		site    string
		desired Desired
		want    []string
	}{
		{"EnsureDBUp", Desired{Start: []string{"db"}, Recreate: true}, []string{"-d", "db"}},
		{"applyNewSbUpgrading step 9", Desired{Start: []string{"db"}, Recreate: true, Docker: dockerApply{NoBuild: true}}, []string{"-d", "--no-build", "db"}},
		{"no-build no-deps serving tier", Desired{Start: []string{"app", "worker"}, Recreate: true, Docker: dockerApply{NoBuild: true, NoDeps: true}}, []string{"-d", "--no-build", "--no-deps", "app", "worker"}},
	}
	for _, c := range cases {
		if got := composeUpArgs(c.desired); !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: composeUpArgs = %v, want %v", c.site, got, c.want)
		}
	}
}

// TestStartAndPullCallersKeepTheirErrors: over a fake Apply, each routed
// start/pull caller asks for the same Desired and returns the error text it
// formatted itself before.
func TestStartAndPullCallersKeepTheirErrors(t *testing.T) {
	runErr := errors.New("exit status 1")
	buildErr := errors.New("compose refused")
	cases := []struct {
		name    string
		call    func(d *Service) error
		apply   error
		want    string
		desired Desired
	}{
		{"EnsureDBUp run failure", func(d *Service) error { return d.EnsureDBUp(context.Background()) },
			&applyError{stage: applyStageStart, err: runErr, output: " no such image \n"},
			"docker compose up -d db: exit status 1 (no such image)",
			Desired{Start: []string{"db"}, Recreate: true, Timeout: 2 * time.Minute, HealthyWithin: 60 * time.Second}},
		{"EnsureDBUp build failure", func(d *Service) error { return d.EnsureDBUp(context.Background()) },
			&applyError{stage: applyStageStart, err: buildErr, notBuilt: true},
			"compose refused",
			Desired{Start: []string{"db"}, Recreate: true, Timeout: 2 * time.Minute, HealthyWithin: 60 * time.Second}},
		// An install gives a fresh database its own health budget, which the
		// runtime learns as HealthyWithin (eqhs2j).
		{"EnsureDBUpWithin install budget", func(d *Service) error { return d.EnsureDBUpWithin(context.Background(), 2*time.Minute) },
			&applyError{stage: applyStageStart, err: runErr},
			"docker compose up -d db: exit status 1 ()",
			Desired{Start: []string{"db"}, Recreate: true, Timeout: 2 * time.Minute, HealthyWithin: 2 * time.Minute}},
		{"pullImagesForCommitShort", func(d *Service) error { return d.pullImagesForCommitShort("abcd1234") },
			&applyError{stage: applyStagePull, err: errors.New("docker compose pull timed out after 10 minutes")},
			"docker compose pull timed out after 10 minutes",
			Desired{Pull: true, Timeout: 10 * time.Minute, Docker: dockerApply{CommitShort: "abcd1234"}}},
		{"startDatabaseAndItsProxy", func(d *Service) error { return d.startDatabaseAndItsProxy(context.Background()) },
			&applyError{stage: applyStageStart, err: errors.New("docker compose start db: exit status 1 (gone)")},
			"docker compose start db: exit status 1 (gone)",
			Desired{Start: []string{"db"}, Docker: dockerApply{Mode: dockerRunUnprepared, StartProxyContainer: true}}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			rt := &fakeApplyObserveRuntime{fakeApplyRuntime: fakeApplyRuntime{err: c.apply}}
			d := &Service{projDir: t.TempDir(), rt: rt}
			err := c.call(d)
			if err == nil || err.Error() != c.want {
				t.Fatalf("error = %v, want %q", err, c.want)
			}
			if len(rt.calls) != 1 || !reflect.DeepEqual(rt.calls[0], c.desired) {
				t.Fatalf("Apply calls = %+v, want [%+v]", rt.calls, c.desired)
			}
		})
	}
}

// fakeApplyObserveRuntime adds an Observe that reports a proxy container, so
// startDatabaseAndItsProxy's absent-proxy refusal does not fire.
type fakeApplyObserveRuntime struct {
	fakeApplyRuntime
}

func (f *fakeApplyObserveRuntime) Observe(context.Context, ObserveQuery) ([]ServiceState, error) {
	return []ServiceState{{ID: "p1", Service: "proxy", State: "exited"}}, nil
}

// TestApplyWithProgressSelectsTheOldRunner: with a progress log the routed
// sites streamed to it under their label and kept the stderr tail; without
// one they kept the combined output. The helper sets exactly that.
func TestApplyWithProgressSelectsTheOldRunner(t *testing.T) {
	projDir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(projDir, "tmp", "upgrade-logs"), 0o755); err != nil {
		t.Fatal(err)
	}
	progress := NewUpgradeLog(projDir, 4, "v0.0.0-rc.test", time.Date(2026, 12, 2, 0, 0, 0, 0, time.UTC))
	runErr := errors.New("exit status 1")
	rt := &fakeApplyRuntime{err: &applyError{stage: applyStageStart, err: runErr, output: "tail"}}
	d := &Service{projDir: projDir, rt: rt}

	out, err := d.applyWithProgress(context.Background(), Desired{Start: []string{"db"}, Recreate: true}, progress, "source-db-compose", "docker compose up")
	if out != "tail" || unwrapApplyError(err) != runErr {
		t.Fatalf("with log: (%q, %v)", out, err)
	}
	got := rt.calls[0].Docker
	if got.Mode != dockerRunLogCapture || got.File != progress.File() || got.Label != "source-db-compose" || got.RunnerName != "docker compose up" || got.Bump == nil {
		t.Fatalf("with log: Docker = %+v", got)
	}

	if _, err := d.applyWithProgress(context.Background(), Desired{Start: []string{"db"}}, nil, "x", "docker compose"); unwrapApplyError(err) != runErr {
		t.Fatalf("without log: %v", err)
	}
	got = rt.calls[1].Docker
	if got.Mode != dockerRunOutput || got.File != nil || got.Label != "" || got.RunnerName != "docker compose" {
		t.Fatalf("without log: Docker = %+v", got)
	}
}

// TestSourceDatabaseConvergeKeepsBuildAndRunTexts: a command that could not be
// built is reported as it is; a failed run carries its output, as before.
func TestSourceDatabaseConvergeKeepsBuildAndRunTexts(t *testing.T) {
	cases := []struct {
		name  string
		apply error
		want  string
	}{
		{"run failure", &applyError{stage: applyStageStart, err: errors.New("exit status 1"), output: " pull access denied \n"},
			"converge database container to restored source configuration: exit status 1 (pull access denied)"},
		{"build failure", &applyError{stage: applyStageStart, err: errors.New("compose refused"), notBuilt: true},
			"converge database container to restored source configuration: compose refused"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			t.Setenv("HOME", t.TempDir())
			// Observe answers the failure path's client containment check.
			rt := &fakeApplyObserveRuntime{fakeApplyRuntime: fakeApplyRuntime{err: c.apply}}
			d := &Service{projDir: t.TempDir(), rt: rt}
			err := d.convergeSourceDatabaseContainer(context.Background(), nil)
			if err == nil || err.Error() != c.want {
				t.Fatalf("error = %v, want %q", err, c.want)
			}
			want := Desired{Start: []string{"db"}, Recreate: true, Timeout: 5 * time.Minute,
				Docker: dockerApply{NoBuild: true, NoDeps: true, RunnerName: "docker compose up", Mode: dockerRunOutput}}
			if len(rt.calls) != 1 || !reflect.DeepEqual(rt.calls[0], want) {
				t.Fatalf("Apply calls = %+v, want [%+v]", rt.calls, want)
			}
		})
	}
}
