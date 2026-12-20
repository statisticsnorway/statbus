package monitor

import (
	"context"
	"testing"
	"time"
)

// A stopped service is named in the services check, so the reading says
// which one to look at (task qm20wj), on a server and on Kubernetes alike.
func TestServicesCheckNamesTheServicesThatAreDown(t *testing.T) {
	now := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	probes := fixtureProbes(now)
	probes.Services = func(context.Context) (ServiceResult, error) {
		return ServiceResult{Running: 4, Total: 5, DBHealthy: true, Down: []string{"app"}}, nil
	}
	check := checkByName(t, Run(context.Background(), probes).Checks, CheckServices)
	if check.Status != StatusCritical || check.Detail != "4/5 running, down: app" {
		t.Fatalf("services check = %s %q, want critical %q", check.Status, check.Detail, "4/5 running, down: app")
	}
}
