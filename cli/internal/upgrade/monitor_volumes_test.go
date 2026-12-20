package upgrade

import (
	"context"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/monitor"
)

// volumeRuntime is a Kubernetes runtime as far as the health reading goes:
// it names its volumes.
type volumeRuntime struct {
	Runtime
	volumes []monitor.Volume
}

func (r volumeRuntime) Volumes() []monitor.Volume { return r.volumes }

func (r volumeRuntime) ServingProbes() *monitor.ServingProbes { return nil }

// In the Kubernetes runtime the health reading's disk check measures each
// of the pod's volumes by its own fill (task p9j6fy), not one disk by the
// server's GB policy.
func TestMonitorProbesMeasureTheRuntimesVolumes(t *testing.T) {
	dir := t.TempDir()
	d := &Service{projDir: dir, rt: volumeRuntime{volumes: []monitor.Volume{
		{Name: "upgrader-home", Path: dir}, {Name: "db-data", Path: dir}, {Name: "db-snapshots", Path: dir}, {Name: "db-backups", Path: dir},
	}}}
	result, err := d.monitorProbes().Disk(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, v := range result.Volumes {
		names = append(names, v.Name)
	}
	if len(names) != 4 || names[0] != "upgrader-home" || names[3] != "db-backups" {
		t.Fatalf("disk check measured %v, want upgrader-home, db-data, db-snapshots, db-backups", names)
	}
}
