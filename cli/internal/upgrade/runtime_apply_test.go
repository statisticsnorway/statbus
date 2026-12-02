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
