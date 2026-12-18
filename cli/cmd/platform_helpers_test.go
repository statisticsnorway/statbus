package cmd

import (
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/platform"
)

// onPlatform declares the platform a test runs sb on, as --server or --k8s
// does (detection does not run); inPod puts it in the statbus-upgrader pod
// (the chart's STATBUS_PLATFORM). The process's choice is forgotten after.
func onPlatform(t *testing.T, p platform.Platform, inPod bool) {
	t.Helper()
	if inPod {
		t.Setenv(platform.PodVariable, platform.PodValue)
	} else {
		t.Setenv(platform.PodVariable, "")
	}
	platform.Force(p)
	t.Cleanup(func() { platform.Force("") })
}
