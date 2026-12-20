package cmd

import (
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/platform"
)

// In the statbus-upgrader pod the proxy is its own pod: sb cert install
// places the files and names ./sb install, which carries them to Caddy
// (doc/kubernetes-install.md, Changing a setting). On a server it restarts
// the local Caddy itself.
func TestCertInstallNextStepFollowsThePlatform(t *testing.T) {
	t.Setenv(platform.PodVariable, platform.PodValue)
	if next := certInstallInPod(); !strings.Contains(next, "./sb install") {
		t.Fatalf("in the pod: %q, want the ./sb install step", next)
	}
	t.Setenv(platform.PodVariable, "")
	if next := certInstallInPod(); next != "" {
		t.Fatalf("on a server: %q, want the local Caddy restart (empty)", next)
	}
}
