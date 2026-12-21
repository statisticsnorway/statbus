//go:build linux || darwin

package cmd

import (
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// The verbs that run at the site's host (upgrade, the upgrader daemon,
// support, the upgrade's post-upgrade fixup) take the server path on a
// server whatever else is on PATH: only the statbus-upgrader pod's variable
// moves them to Kubernetes (platform.InUpgraderPod). A server whose operator
// also has kubectl with a current context is still a server.
func TestUpgradeVerbsOnAServerWithKubectlTakeTheServerPath(t *testing.T) {
	bothPlatformsHere(t)
	var given *upgrade.Service
	orig := podRuntime
	podRuntime = func(d *upgrade.Service) error { given = d; return nil }
	t.Cleanup(func() { podRuntime = orig })

	if _, err := newUpgradeService(t.TempDir()); err != nil {
		t.Fatalf("newUpgradeService on a server with kubectl configured: %v", err)
	}
	if given != nil {
		t.Fatalf("on a server the verbs' Service keeps the server runtime, got the pod runtime")
	}
}

// The upgrade's own post-upgrade fixup (./sb install --non-interactive
// --post-upgrade-fixup, run by the upgrader) installs on the platform the
// upgrader runs on: the server here, though kubectl is configured too.
func TestPostUpgradeFixupOnAServerWithKubectlTakesTheServerPath(t *testing.T) {
	bothPlatformsHere(t)
	took := ""
	oldK8s, oldServer, oldFixup, oldNI := installK8sPath, installServerPath, postUpgradeFixup, nonInteractive
	installK8sPath = func() error { took = "k8s"; return nil }
	installServerPath = func() error { took = "server"; return nil }
	postUpgradeFixup, nonInteractive = true, true
	t.Cleanup(func() {
		installK8sPath, installServerPath, postUpgradeFixup, nonInteractive = oldK8s, oldServer, oldFixup, oldNI
	})

	if err := installCmd.RunE(installCmd, nil); err != nil {
		t.Fatalf("post-upgrade fixup on a server with kubectl configured: %v", err)
	}
	if took != "server" {
		t.Fatalf("post-upgrade fixup took the %q path, want server", took)
	}
}
