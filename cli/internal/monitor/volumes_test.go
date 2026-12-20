package monitor

import (
	"context"
	"testing"
)

// On Kubernetes the disk check reports each mounted volume against its own
// size: one above 80% full warns, one above 90% is critical, and the
// reading names the full volume (task p9j6fy).
func TestDiskCheckJudgesEachVolumeByItsOwnFill(t *testing.T) {
	gb := uint64(1024 * 1024 * 1024 / 4096)
	for _, c := range []struct {
		name       string
		backups    VolumeUsage
		wantStatus Status
		wantDetail string
	}{
		{"all fine", volumeUsage("db-backups", 10*gb, 7*gb, 7*gb, 4096), StatusOK, "4 volumes, fullest db-data 50% full (5 GB free)"},
		{"past 80%", volumeUsage("db-backups", 10*gb, gb*3/2, gb*3/2, 4096), StatusWarning, "db-backups 85% full (1 GB free)"},
		{"past 90%", volumeUsage("db-backups", 10*gb, gb/2, gb/2, 4096), StatusCritical, "db-backups 95% full (0 GB free)"},
	} {
		t.Run(c.name, func(t *testing.T) {
			probe := func(context.Context) (DiskResult, error) {
				return DiskResult{Volumes: []VolumeUsage{
					volumeUsage("upgrader-home", 10*gb, 9*gb, 9*gb, 4096),
					volumeUsage("db-data", 10*gb, 5*gb, 5*gb, 4096),
					volumeUsage("db-snapshots", 10*gb, 8*gb, 8*gb, 4096),
					c.backups,
				}}, nil
			}
			got := diskCheck(context.Background(), probe)
			if got.Status != c.wantStatus || got.Detail != c.wantDetail {
				t.Fatalf("disk check = %s %q, want %s %q", got.Status, got.Detail, c.wantStatus, c.wantDetail)
			}
		})
	}
}

// VolumesDiskProbe measures every volume it is given.
func TestVolumesDiskProbeMeasuresEachVolume(t *testing.T) {
	dir := t.TempDir()
	result, err := VolumesDiskProbe([]Volume{{"upgrader-home", dir}, {"db-backups", dir}})(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(result.Volumes) != 2 || result.Volumes[0].Name != "upgrader-home" || result.Volumes[1].Name != "db-backups" {
		t.Fatalf("volumes %+v, want upgrader-home and db-backups", result.Volumes)
	}
	if u := result.Volumes[0].Used; u <= 0 || u >= 1 {
		t.Fatalf("fill %v of a real filesystem, want between 0 and 1", u)
	}
	if _, err := VolumesDiskProbe([]Volume{{"db-data", dir + "/absent"}})(context.Background()); err == nil {
		t.Fatal("an unmeasurable volume gave a reading; want an error (unknown)")
	}
}
