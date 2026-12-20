package upgrade

import (
	"context"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/monitor"
)

// servingRuntime is a Kubernetes runtime as far as the health reading
// goes: it measures the serving services through its platform.
type servingRuntime struct {
	Runtime
	probes *monitor.ServingProbes
}

func (r servingRuntime) Volumes() []monitor.Volume             { return nil }
func (r servingRuntime) ServingProbes() *monitor.ServingProbes { return r.probes }

// The health reading takes the runtime's services, api and site probes
// where it has them (task qm20wj), not the server's docker compose ones.
func TestMonitorProbesTakeTheRuntimesServingProbes(t *testing.T) {
	want := monitor.ServiceResult{Running: 5, Total: 5, DBHealthy: true}
	d := &Service{projDir: t.TempDir(), rt: servingRuntime{probes: &monitor.ServingProbes{
		Services: func(context.Context) (monitor.ServiceResult, error) { return want, nil },
		API:      func(context.Context) (bool, error) { return true, nil },
		Site:     func(context.Context) (monitor.SiteResult, error) { return monitor.SiteResult{Answered: true}, nil },
	}}}
	probes := d.monitorProbes()
	if got, err := probes.Services(context.Background()); err != nil || got.Running != want.Running || !got.DBHealthy {
		t.Fatalf("services = %+v, %v; want the runtime's %+v", got, err, want)
	}
	if ready, err := probes.API(context.Background()); err != nil || !ready {
		t.Fatalf("api = %v, %v; want the runtime's true", ready, err)
	}
	if site, err := probes.Site(context.Background()); err != nil || !site.Answered {
		t.Fatalf("site = %+v, %v; want the runtime's answered", site, err)
	}
}
