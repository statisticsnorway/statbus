package upgrade

import (
	"context"
	"errors"
	"testing"
	"time"
)

// fakeIdentityRuntime answers Observe with fixed states whose identity
// accessors return fixed answers, and records the queries and reads.
type fakeIdentityRuntime struct {
	Runtime
	states  []ServiceState
	err     error
	queries []ObserveQuery
	reads   []string
}

func (f *fakeIdentityRuntime) Observe(_ context.Context, q ObserveQuery) ([]ServiceState, error) {
	f.queries = append(f.queries, q)
	return f.states, f.err
}

func (f *fakeIdentityRuntime) state(service, state, ref string, refErr error) ServiceState {
	return ServiceState{ID: service + "-id", Service: service, State: state, Image: "sha256:display",
		RequestedImage: func(context.Context) (string, error) {
			f.reads = append(f.reads, "requested:"+service)
			return ref, refErr
		},
		DaemonImageID: func(context.Context) (string, error) {
			f.reads = append(f.reads, "daemon:"+service)
			return "", errors.New("not read here")
		},
	}
}

// TestContainersAtFlagTargetThroughObserve: the at-target check lists only
// running services and reads each version-tracked container's requested
// image in order, stopping at the first unprovable one with its old text.
func TestContainersAtFlagTargetThroughObserve(t *testing.T) {
	flag := UpgradeFlag{CommitSHA: "abcd1234ffffffffffffffffffffffffffffffff"}
	t.Run("all at target", func(t *testing.T) {
		f := &fakeIdentityRuntime{}
		for _, svc := range []string{"db", "app", "worker", "proxy", "rest"} {
			f.states = append(f.states, f.state(svc, "running", "ghcr.io/x/"+svc+":abcd1234", nil))
		}
		d := &Service{projDir: t.TempDir(), rt: f}
		ok, mismatched := d.containersAtFlagTarget(context.Background(), flag)
		if !ok {
			t.Fatalf("not at target: %v", mismatched)
		}
		if len(f.queries) != 1 || f.queries[0] != (ObserveQuery{}) {
			t.Fatalf("queries = %+v, want one running-only listing", f.queries)
		}
		want := "requested:db,requested:app,requested:worker,requested:proxy"
		if got := join(f.reads); got != want {
			t.Fatalf("reads = %s, want %s", got, want)
		}
	})
	t.Run("inspect failure", func(t *testing.T) {
		f := &fakeIdentityRuntime{}
		f.states = append(f.states, f.state("db", "running", "", errors.New("no such container")))
		d := &Service{projDir: t.TempDir(), rt: f}
		ok, mismatched := d.containersAtFlagTarget(context.Background(), flag)
		if ok || len(mismatched) != 1 || mismatched[0].Reason != "requested image reference unprovable: docker inspect Config.Image failed: no such container" {
			t.Fatalf("got (%v, %+v)", ok, mismatched)
		}
	})
	t.Run("ps failure keeps its text", func(t *testing.T) {
		f := &fakeIdentityRuntime{err: &observeError{stage: observeStageRun, err: errors.New("exit status 1"), stderr: "daemon down"}}
		d := &Service{projDir: t.TempDir(), rt: f}
		_, mismatched := d.containersAtFlagTarget(context.Background(), flag)
		if len(mismatched) != 1 || mismatched[0].Reason != "compose ps failed: exit status 1 (stderr: daemon down)" {
			t.Fatalf("got %+v", mismatched)
		}
	})
}

// TestWaitForDBHealthThroughObserve: the health wait asks only for the db's
// health and returns once it is healthy.
func TestWaitForDBHealthThroughObserve(t *testing.T) {
	f := &fakeIdentityRuntime{states: []ServiceState{{Service: "db", Healthy: true}}}
	d := &Service{projDir: t.TempDir(), rt: f}
	probes := 0
	if err := d.waitForDBHealthProgress(5*time.Second, func() { probes++ }); err != nil {
		t.Fatal(err)
	}
	if probes != 1 || len(f.queries) != 1 || f.queries[0] != (ObserveQuery{HealthOf: "db"}) {
		t.Fatalf("probes=%d queries=%+v", probes, f.queries)
	}
}

func join(s []string) string {
	out := ""
	for i, v := range s {
		if i > 0 {
			out += ","
		}
		out += v
	}
	return out
}
