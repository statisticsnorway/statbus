package cmd

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/statisticsnorway/statbus/cli/internal/config"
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
	u, err := useKubernetesRuntime(d)
	if err != nil {
		return err
	}
	if err := k8s.PrepareStatBusClone(filepath.Join(u.DataDir, "statbus-git"), projDir, statbusRepository, string(commitSHA)); err != nil {
		return fmt.Errorf("upgrader pod: StatBus clone on the data volume: %w", err)
	}
	// The upgrader runs ./sb in the project directory (boot migrate, users),
	// as on a server; in the image the program is this executable.
	if err := k8s.LinkProgram(projDir); err != nil {
		return fmt.Errorf("upgrader pod: %w", err)
	}
	// Bridge until S3.7 (c1b7dx check 8): a new site's first pod applies
	// every migration and creates the first users here, as upgrader-serve
	// did. S3.7 deletes this: sb install in the pod does the first install,
	// as on a server.
	if err := k8sInstallStep(u); err != nil {
		return fmt.Errorf("upgrader pod: install step: %w", err)
	}
	return nil
}

// useKubernetesRuntime gives d the pod's Git runtime and pod host, from the
// chart's environment; the StatBus clone and the program link are already in
// place (the upgrader pod's start prepared them).
func useKubernetesRuntime(d *upgrade.Service) (*k8s.Upgrade, error) {
	k8sUpgradeRepo = envOr("STATBUS_SITE_REPO", k8sUpgradeRepo)
	k8sUpgradeGitOps = envOr("STATBUS_GITOPS", k8sUpgradeGitOps)
	k8sUpgradeSiteURL = envOr("SITE_URL", k8sUpgradeSiteURL)
	u, err := k8sUpgrader()
	if err != nil {
		return nil, fmt.Errorf("upgrader pod: %w", err)
	}
	rt := &k8s.GitRuntime{Upgrade: u}
	d.UseRuntime(rt)
	d.UseHost(&k8s.PodHost{Log: os.Stdout, Runtime: rt})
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
