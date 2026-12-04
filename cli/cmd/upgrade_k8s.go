package cmd

import (
	"context"
	"fmt"
	"os"

	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/k8s"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// platformKubernetes is STATBUS_PLATFORM in the upgrader pod (the chart sets
// it): `sb upgrade service` then drives the site repository and the cluster
// (k8s.GitRuntime) instead of Docker Compose. Anywhere else the variable is
// unset and the server runtime runs as before.
const platformKubernetes = "kubernetes"

// onKubernetes reports whether this process is the upgrader pod's.
func onKubernetes() bool { return os.Getenv("STATBUS_PLATFORM") == platformKubernetes }

// useKubernetes makes d the upgrader pod's: the Git runtime drives the
// site. The pod is otherwise the server host (doc/design/k8s-host-pod.md):
// the checkout at ~/statbus, its ./sb, and the statbus-upgrader supervisor
// answering systemctl, so the rest of the upgrade is the server's.
func useKubernetes(d *upgrade.Service) error {
	_, err := useKubernetesRuntime(d)
	return err
}

// useKubernetesRuntime gives d the pod's Git runtime, from the chart's
// environment.
func useKubernetesRuntime(d *upgrade.Service) (*k8s.Upgrade, error) {
	k8sUpgradeRepo = envOr("STATBUS_SITE_REPO", k8sUpgradeRepo)
	k8sUpgradeGitOps = envOr("STATBUS_GITOPS", k8sUpgradeGitOps)
	k8sUpgradeSiteURL = envOr("SITE_URL", k8sUpgradeSiteURL)
	u, err := k8sUpgrader()
	if err != nil {
		return nil, fmt.Errorf("upgrader pod: %w", err)
	}
	d.UseRuntime(&k8s.GitRuntime{Upgrade: u})
	return u, nil
}

// runK8sInstall is sb install in the upgrader pod: the operator's deliberate
// repair. An upgrade recorded on the data volume (a park, a held-closed
// rollback) goes through the same crash recovery a server's sb install runs,
// on the pod's runtime and host. A first install in the pod is S3.7's other
// half; today the upgrader pod's start does it.
func runK8sInstall() error {
	projDir := config.ProjectDir()
	flag, err := upgrade.ReadFlagFile(projDir)
	if err != nil {
		return fmt.Errorf("read the upgrade marker: %w", err)
	}
	if flag != nil {
		fmt.Printf("Repairing upgrade %d to %s (%s) ...\n", flag.ID, upgrade.ShortForDisplay(flag.CommitSHA), flag.Phase)
		if err := runCrashRecovery(projDir, nil); err != nil {
			return err
		}
	}
	// As a server's install ends: no upgrade owns the site now, so a
	// read-only window still on is residue (STATBUS-209 ARM A), and the
	// serving services run at the site's version.
	ctx := context.Background()
	svc := upgrade.NewService(projDir, true, version, commit)
	defer svc.Close()
	if _, err := useKubernetesRuntime(svc); err != nil {
		return err
	}
	if err := svc.LoadConfigAndConnect(ctx); err != nil {
		return fmt.Errorf("connect to the database: %w", err)
	}
	svc.ClearStaleReadOnlyWindowIfUnowned(ctx)
	fmt.Println("Starting the serving services ...")
	if err := svc.StartServingServices(ctx); err != nil {
		return fmt.Errorf("start the serving services: %w", err)
	}
	fmt.Println("Starting the serving services ... ok")
	return nil
}
