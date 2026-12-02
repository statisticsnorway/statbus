package cmd

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/statisticsnorway/statbus/cli/internal/k8s"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// platformKubernetes is STATBUS_PLATFORM in the upgrader pod (the chart sets
// it): `sb upgrade service` then drives the site repository and the cluster
// (k8s.GitRuntime) and runs in a pod (k8s.PodHost) instead of driving Docker
// under systemd. Anywhere else the variable is unset and the server upgrader
// runs as before.
const platformKubernetes = "kubernetes"

// statbusRepository is where the pod's StatBus clone fetches releases and
// their signed commits, as a server's checkout does from origin.
const statbusRepository = "https://github.com/statisticsnorway/statbus.git"

// onKubernetes reports whether this process is the upgrader pod's.
func onKubernetes() bool { return os.Getenv("STATBUS_PLATFORM") == platformKubernetes }

// useKubernetes makes d the upgrader pod's: the StatBus clone on the data
// volume answers git in the project directory (discovery and signatures),
// the Git runtime drives the site, and the pod host says what the platform
// does instead of systemd, config generation and the program swap.
func useKubernetes(d *upgrade.Service, projDir string) error {
	k8sUpgradeRepo = envOr("STATBUS_SITE_REPO", k8sUpgradeRepo)
	k8sUpgradeGitOps = envOr("STATBUS_GITOPS", k8sUpgradeGitOps)
	k8sUpgradeSiteURL = envOr("SITE_URL", k8sUpgradeSiteURL)
	u, err := k8sUpgrader()
	if err != nil {
		return fmt.Errorf("upgrader pod: %w", err)
	}
	if err := k8s.PrepareStatBusClone(filepath.Join(u.DataDir, "statbus-git"), projDir, statbusRepository, string(commitSHA)); err != nil {
		return fmt.Errorf("upgrader pod: StatBus clone on the data volume: %w", err)
	}
	// The upgrader runs ./sb in the project directory (boot migrate, users),
	// as on a server; in the image the program is this executable.
	if err := k8s.LinkProgram(projDir); err != nil {
		return fmt.Errorf("upgrader pod: %w", err)
	}
	rt := &k8s.GitRuntime{Upgrade: u}
	d.UseRuntime(rt)
	d.UseHost(&k8s.PodHost{Log: os.Stdout, Runtime: rt})
	// Bridge until S3.7 (c1b7dx check 8): a new site's first pod applies
	// every migration and creates the first users here, as upgrader-serve
	// did. S3.7 deletes this: sb install in the pod does the first install,
	// as on a server.
	if err := k8sInstallStep(u); err != nil {
		return fmt.Errorf("upgrader pod: install step: %w", err)
	}
	return nil
}
