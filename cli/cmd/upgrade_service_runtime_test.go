package cmd

import (
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/platform"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// The one-shot upgrade verbs (check, register, apply, schedule, dismiss,
// apply-latest) build their Service with newUpgradeService, as the daemon
// does: in the upgrader pod it drives the pod's runtime, so a verb judges
// what the daemon judges (a tag registered by hand on a Git-mirror site is
// born with the registry runtime's release builds, task 93hw46).
func TestUpgradeVerbsRunOnThePodRuntime(t *testing.T) {
	var given *upgrade.Service
	orig := podRuntime
	podRuntime = func(d *upgrade.Service) error { given = d; return nil }
	t.Cleanup(func() { podRuntime = orig })

	onPlatform(t, platform.Kubernetes, true)
	d, err := newUpgradeService(t.TempDir())
	if err != nil {
		t.Fatalf("newUpgradeService in the pod: %v", err)
	}
	if given == nil || given != d {
		t.Fatalf("in the upgrader pod the verbs' Service got the pod runtime: %v, want the Service built", given)
	}

	given = nil
	onPlatform(t, platform.Server, false)
	if _, err := newUpgradeService(t.TempDir()); err != nil {
		t.Fatalf("newUpgradeService on a server: %v", err)
	}
	if given != nil {
		t.Fatalf("on a server the verbs' Service keeps the server runtime, got the pod runtime")
	}
}
