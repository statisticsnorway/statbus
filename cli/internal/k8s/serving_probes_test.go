package k8s

import (
	"context"
	"reflect"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/monitor"
)

// On Kubernetes the health reading measures the serving services through
// the cluster (task qm20wj): each workload's pod readiness, and the API as
// the rest pod's readiness on its Service, with the server's check names
// and readings.
func TestServingProbesReadTheWorkloads(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	probes := g.ServingProbes()
	if probes == nil || probes.Services == nil || probes.API == nil || probes.Site == nil {
		t.Fatalf("ServingProbes = %+v, want services, api and site probes", probes)
	}
	ctx := context.Background()
	services, err := probes.Services(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if want := (monitor.ServiceResult{Running: 5, Total: 5, DBHealthy: true}); !reflect.DeepEqual(services, want) {
		t.Fatalf("healthy site: services = %+v, want %+v", services, want)
	}
	if ready, err := probes.API(ctx); err != nil || !ready {
		t.Fatalf("healthy site: api ready = %v, %v; want true", ready, err)
	}

	f.mu.Lock()
	f.running["app"] = false
	f.running["rest"] = false
	f.mu.Unlock()
	services, err = probes.Services(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if want := (monitor.ServiceResult{Running: 3, Total: 5, DBHealthy: true, Down: []string{"rest", "app"}}); !reflect.DeepEqual(services, want) {
		t.Fatalf("app and rest stopped: services = %+v, want %+v", services, want)
	}
	if ready, _ := probes.API(ctx); ready {
		t.Fatal("rest stopped: api ready = true, want false")
	}
}
