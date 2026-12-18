package upgrade

import (
	"context"
	"errors"
	"fmt"
	"reflect"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/compose"
)

// fakeObserveRuntime answers Observe the way dockerRuntime.Observe does for a
// given `docker compose ps -a --format json` outcome: the parsed output, or
// the stage error the command build, run or parse would produce.
type fakeObserveRuntime struct {
	Runtime
	out      []byte
	buildErr error
	runErr   error
	stderr   string
}

func (f fakeObserveRuntime) Observe(context.Context, ObserveQuery) ([]ServiceState, error) {
	if f.buildErr != nil {
		return nil, &observeError{stage: observeStageBuild, err: f.buildErr}
	}
	if f.runErr != nil {
		return nil, &observeError{stage: observeStageRun, err: f.runErr, stderr: f.stderr}
	}
	return parseObservedServices(f.out)
}

// The old derivations, as they read `docker compose ps -a --format json`
// before Observe existed (c1b7dx step 2 group 2b parent), kept here as the
// reference the routed callers must match.

func oldVerifyRecoveryClientsStopped(out []byte, buildErr, runErr error, stderr string) error {
	// master's liveComposeServices (1395y7) wraps a build failure like the others.
	if buildErr != nil {
		return fmt.Errorf("verify application services remain stopped during recovery: %w", buildErr)
	}
	if runErr != nil {
		return fmt.Errorf("verify application services remain stopped during recovery: docker compose ps -a: %w (stderr: %s)", runErr, stderr)
	}
	entries, err := compose.ParsePsJSON(out)
	if err != nil {
		return fmt.Errorf("verify application services remain stopped during recovery: %w", err)
	}
	var live []string
	for _, entry := range entries {
		if !recoveryHeldClosedServices[entry.Service] {
			continue
		}
		switch entry.State {
		case "exited", "created", "dead":
			continue
		default:
			live = append(live, fmt.Sprintf("%s (%s)", entry.Service, entry.State))
		}
	}
	if len(live) != 0 {
		return &RecoveryClientsLiveError{Services: live}
	}
	return nil
}

func oldProxyContainerMissing(out []byte, buildErr, runErr error, stderr string) (bool, error) {
	if buildErr != nil {
		return false, buildErr
	}
	if runErr != nil {
		return false, fmt.Errorf("docker compose ps -a: %w (stderr: %s)", runErr, stderr)
	}
	entries, err := compose.ParsePsJSON(out)
	if err != nil {
		return false, err
	}
	for _, e := range entries {
		if e.Service == "proxy" {
			return false, nil
		}
	}
	return true, nil
}

func oldSourceServingPsError(out []byte, buildErr, runErr error, stderr string) error {
	if buildErr != nil {
		return &sourceServingEraUnknownError{Detail: fmt.Sprintf("construct serving container inspection: %v", buildErr)}
	}
	if runErr != nil {
		return &sourceServingEraUnknownError{Detail: fmt.Sprintf("inspect serving containers: docker compose ps -a: %v (stderr: %s)", runErr, stderr)}
	}
	if _, err := compose.ParsePsJSON(out); err != nil {
		return &sourceServingEraUnknownError{Detail: fmt.Sprintf("parse serving container identities: %v", err)}
	}
	return nil
}

func errText(err error) string {
	if err == nil {
		return "<nil>"
	}
	return fmt.Sprintf("%T: %s", err, err.Error())
}

// TestObserveCallersMatchOldDerivations feeds the same ps outcomes through
// the old inline derivations and the Observe-routed callers and requires the
// same results, error types and error texts.
func TestObserveCallersMatchOldDerivations(t *testing.T) {
	cases := []struct {
		name     string
		out      string
		buildErr error
		runErr   error
		stderr   string
	}{
		{name: "empty project", out: ""},
		{name: "all stopped with proxy", out: `{"ID":"a1","Service":"app","State":"exited","Image":"app:1"}
{"ID":"w1","Service":"worker","State":"created","Image":"worker:1"}
{"ID":"r1","Service":"rest","State":"dead","Image":"rest:1"}
{"ID":"d1","Service":"db","State":"running","Image":"db:1","ImageID":"sha256:abc"}
{"ID":"p1","Service":"proxy","State":"exited","Image":"proxy:1"}`},
		{name: "clients live, no proxy", out: `{"ID":"a1","Service":"app","State":"running","Image":"app:1"}

{"ID":"w1","Service":"worker","State":"restarting","Image":"worker:1"}
{"ID":"d1","Service":"db","State":"running","Image":"db:1"}`},
		{name: "array form", out: `[{"ID":"r1","Service":"rest","State":"paused"},{"ID":"p1","Service":"proxy","State":"running"}]`},
		{name: "malformed line", out: `{"ID":"a1","Service":"app"` + "\n" + `not json`},
		{name: "malformed array", out: `[{"ID":`},
		{name: "build failure", buildErr: errors.New("docker compose refused: unknown project")},
		{name: "run failure", runErr: errors.New("exit status 1"), stderr: "Cannot connect to the Docker daemon"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			d := &Service{projDir: t.TempDir(), rt: fakeObserveRuntime{out: []byte(c.out), buildErr: c.buildErr, runErr: c.runErr, stderr: c.stderr}}
			ctx := context.Background()

			wantVerify := oldVerifyRecoveryClientsStopped([]byte(c.out), c.buildErr, c.runErr, c.stderr)
			gotVerify := d.verifyRecoveryClientsStopped(ctx)
			if errText(gotVerify) != errText(wantVerify) {
				t.Errorf("verifyRecoveryClientsStopped = %s, want %s", errText(gotVerify), errText(wantVerify))
			}
			if !errors.Is(gotVerify, c.runErr) && c.runErr != nil {
				t.Errorf("verifyRecoveryClientsStopped no longer wraps the run error")
			}

			wantMissing, wantMissingErr := oldProxyContainerMissing([]byte(c.out), c.buildErr, c.runErr, c.stderr)
			gotMissing, gotMissingErr := d.proxyContainerMissing(ctx)
			if gotMissing != wantMissing || errText(gotMissingErr) != errText(wantMissingErr) {
				t.Errorf("proxyContainerMissing = (%v, %s), want (%v, %s)", gotMissing, errText(gotMissingErr), wantMissing, errText(wantMissingErr))
			}

			wantServingErr := oldSourceServingPsError([]byte(c.out), c.buildErr, c.runErr, c.stderr)
			if wantServingErr != nil {
				_, gotServingErr := d.sourceServingContainerEntries(ctx)
				if errText(gotServingErr) != errText(wantServingErr) {
					t.Errorf("sourceServingContainerEntries error = %s, want %s", errText(gotServingErr), errText(wantServingErr))
				}
			}
		})
	}
}

// TestParseObservedServicesKeepsEveryPsField: ServiceState carries each
// compose.PsEntry field unchanged, so converting back for the serving-era
// checks is lossless.
func TestParseObservedServicesKeepsEveryPsField(t *testing.T) {
	out := []byte(`{"ID":"d1","Service":"db","State":"running","Image":"ghcr.io/x/db:abcd1234","ImageID":"sha256:ff"}`)
	states, err := parseObservedServices(out)
	if err != nil {
		t.Fatal(err)
	}
	entries, err := compose.ParsePsJSON(out)
	if err != nil {
		t.Fatal(err)
	}
	back := make([]compose.PsEntry, len(states))
	for i, s := range states {
		back[i] = compose.PsEntry{ID: s.ID, Service: s.Service, State: s.State, Image: s.Image, ImageID: s.ImageID}
	}
	if !reflect.DeepEqual(back, entries) {
		t.Fatalf("round trip = %+v, want %+v", back, entries)
	}
	// Every compose.PsEntry field has a ServiceState field of the same name.
	st := reflect.TypeOf(ServiceState{})
	for i := 0; i < reflect.TypeOf(compose.PsEntry{}).NumField(); i++ {
		name := reflect.TypeOf(compose.PsEntry{}).Field(i).Name
		if _, ok := st.FieldByName(name); !ok {
			t.Fatalf("ServiceState does not carry compose.PsEntry.%s", name)
		}
	}
}
