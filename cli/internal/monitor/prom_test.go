package monitor

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// promFixture is a reading with every probe answering, so every numeric
// value the checks measure is present.
func promFixture() Reading {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	return Run(context.Background(), Probes{
		Now:     func() time.Time { return now },
		Version: "v2026.12.0",
		Services: func(context.Context) (ServiceResult, error) {
			return ServiceResult{Running: 4, Total: 5, DBHealthy: true, Down: []string{"worker"}}, nil
		},
		API: func(context.Context) (bool, error) { return true, nil },
		Site: func(context.Context) (SiteResult, error) {
			return SiteResult{Answered: true, HasCert: true, CertDays: 40}, nil
		},
		Disk: func(context.Context) (DiskResult, error) {
			return DiskResult{Volumes: []VolumeUsage{{Name: "db", Used: 0.5, FreeGB: 10}, {Name: "backups", Used: 0.85, FreeGB: 3}}}, nil
		},
		Backups: func(context.Context) (BackupResult, error) {
			return BackupResult{Enabled: true, Newest: now.Add(-2 * time.Hour), Interval: 24 * time.Hour}, nil
		},
		Upgrader: func(context.Context) (UpgraderResult, error) { return UpgraderResult{}, errUnavailable },
		Worker:   func(context.Context) (WorkerResult, error) { return WorkerResult{FailedLastHour: 2, Stuck: 1}, nil },
	})
}

type unavailable struct{}

func (unavailable) Error() string { return "unavailable" }

var errUnavailable error = unavailable{}

// TestRenderPrometheusCarriesEveryCheckAndItsNumbers is the /metrics
// contract: one statbus_check_status per check with the Nagios severity, the
// reading's time and version, and the numbers the checks measured.
func TestRenderPrometheusCarriesEveryCheckAndItsNumbers(t *testing.T) {
	reading := promFixture()
	text := RenderPrometheus(reading)

	want := []string{
		`statbus_check_status{check="services"} 2`,
		`statbus_check_status{check="api"} 0`,
		`statbus_check_status{check="site"} 0`,
		`statbus_check_status{check="disk"} 1`,
		`statbus_check_status{check="backups"} 0`,
		`statbus_check_status{check="upgrader"} 3`,
		`statbus_check_status{check="worker"} 2`,
		`statbus_status 3`,
		`statbus_upgrading 0`,
		`statbus_reading_timestamp_seconds 1797854400`,
		`statbus_info{version="v2026.12.0"} 1`,
		`statbus_services_running 4`,
		`statbus_services_required 5`,
		`statbus_certificate_expiry_seconds 3456000`,
		`statbus_volume_used_ratio{volume="backups"} 0.85`,
		`statbus_volume_used_ratio{volume="db"} 0.5`,
		`statbus_volume_free_bytes{volume="db"} 10737418240`,
		`statbus_backup_age_seconds 7200`,
		`statbus_worker_tasks_failed_last_hour 2`,
		`statbus_worker_tasks_stuck 1`,
	}
	lines := map[string]bool{}
	for _, line := range strings.Split(text, "\n") {
		lines[line] = true
	}
	for _, w := range want {
		if !lines[w] {
			t.Errorf("missing line %q in:\n%s", w, text)
		}
	}
	if got := strings.Count(text, "statbus_check_status{"); got != len(reading.Checks) {
		t.Errorf("statbus_check_status samples = %d, want %d", got, len(reading.Checks))
	}
	if !strings.HasSuffix(text, "\n") {
		t.Errorf("exposition must end with a newline")
	}
}

// TestRenderPrometheusOneServerDisk covers the server shape: one disk in GB,
// no volumes.
func TestRenderPrometheusOneServerDisk(t *testing.T) {
	reading := Run(context.Background(), Probes{
		Disk: func(context.Context) (DiskResult, error) {
			return DiskResult{FreeGB: 42, MinimumGB: 5, RecommendedGB: 20}, nil
		},
	})
	text := RenderPrometheus(reading)
	if !strings.Contains(text, "\nstatbus_disk_free_bytes 45097156608\n") {
		t.Errorf("missing disk free gauge in:\n%s", text)
	}
}

// TestWriteReadingWritesMetricsBesideTheJSON: the one writer renders both
// files from the same reading.
func TestWriteReadingWritesMetricsBesideTheJSON(t *testing.T) {
	projectDir := t.TempDir()
	reading := promFixture()
	if err := WriteReading(projectDir, reading); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(CacheDir(projectDir), "monitor.prom"))
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != RenderPrometheus(reading) {
		t.Errorf("monitor.prom differs from RenderPrometheus(reading):\n%s", data)
	}
}

// TestUpgradingReadingIsUpgradingInMetrics: a planned upgrade shows as
// statbus_upgrading 1 with the warning severity, never as an outage.
func TestUpgradingReadingIsUpgradingInMetrics(t *testing.T) {
	reading := UpgradingReading(promFixture(), "v2", time.Unix(100, 0))
	text := RenderPrometheus(reading)
	for _, w := range []string{"\nstatbus_upgrading 1\n", "\nstatbus_status 1\n", `statbus_info{version="v2"} 1`} {
		if !strings.Contains(text, w) {
			t.Errorf("missing %q in:\n%s", w, text)
		}
	}
}
