package cmd

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/statisticsnorway/statbus/cli/internal/dbroles"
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

// beginK8sInstall is step 1 and the start of step 2 of runK8sInstall: the
// operator's install repairs a recorded upgrade, takes the lifecycle lock
// and stops the upgrader; the upgrader's own fixup (bypass) does none of
// these, its parent holding the site. The caller runs release when the
// install is done with the lock.
func beginK8sInstall(projDir string, bypass bool) (release func(), err error) {
	if !bypass {
		flag, err := upgrade.ReadFlagFile(projDir)
		if err != nil {
			return nil, fmt.Errorf("read the upgrade marker: %w", err)
		}
		if flag != nil {
			fmt.Printf("Repairing upgrade %d to %s (%s) ...\n", flag.ID, upgrade.ShortForDisplay(flag.CommitSHA), flag.Phase)
			if err := runCrashRecovery(projDir, nil); err != nil {
				return nil, err
			}
		}
	}
	release, err = acquireOrBypass(projDir, bypass, nil)
	if err != nil {
		return nil, err
	}
	if serviceInstance(projDir) == "" {
		release()
		return nil, fmt.Errorf("could not determine the upgrader's unit name (USER is unset)")
	}
	if _, err := stopUpgraderForInstall(bypass); err != nil {
		release()
		return nil, err
	}
	return release, nil
}

// runK8sInstall is sb install in the upgrader pod, the pod's counterpart of
// a server's install on its checkout (~/statbus with its ./sb): the first
// install on the pod's first start, and the operator's repair after it.
//
//  1. An upgrade recorded in the marker goes through the same crash recovery
//     a server's install runs; it quiesces the upgrader through
//     UpgraderManager first.
//  2. Under the lifecycle lock: the upgrader is stopped, the checkout's HEAD
//     must verify against a trusted signer of .env.config, the database runs
//     at the checkout's version (a Recreate start commits the version and
//     its chart to the site repository), migrations and .users.yml apply,
//     a stale read-only window is lifted, the serving services start, and
//     the upgrader's unit is installed and enabled.
//  3. The upgrader starts after the lock is released.
//
// The upgrader's own post-upgrade fixup (bypass, as runInstall defines it)
// is the upgrader's child: as on a server it takes no lock and neither stops
// nor starts the upgrader (acquireOrBypass, stopUpgraderForInstall), and the
// unit is installed for the handover the parent makes by exiting 42.
func runK8sInstall() error {
	projDir, err := installProjectDir()
	if err != nil {
		return err
	}
	bypass := postUpgradeFixup || os.Getenv("STATBUS_POST_UPGRADE_FIXUP") == "1"
	release, err := beginK8sInstall(projDir, bypass)
	if err != nil {
		return err
	}
	released := false
	defer func() {
		if !released {
			release()
		}
	}()
	instance := serviceInstance(projDir)
	if !checkSignersDone(projDir) {
		return fmt.Errorf("the checkout's HEAD does not verify against a trusted signer in .env.config (UPGRADE_TRUSTED_SIGNER_*); add the release signer on the workstation (./sb upgrade trust-key add <github-user>), then ./sb k8s seal and apply")
	}

	ctx := context.Background()
	svc := upgrade.NewService(projDir, true, version, commit)
	defer svc.Close()
	u, err := useKubernetesRuntime(svc)
	if err != nil {
		return err
	}
	fmt.Println("Starting the database at this version ...")
	// As a server's install waits for a fresh database (install_services.go).
	if err := svc.EnsureDBUpWithin(ctx, servicesDBHealthyBudget); err != nil {
		return fmt.Errorf("start the database: %w", err)
	}
	// As a server's install does once the database is healthy, before
	// anything logs in over TCP (install_services.go).
	changed, err := svc.SyncRolePasswords(ctx)
	if err != nil {
		return fmt.Errorf("could not make the database passwords match .env.credentials: %w", err)
	}
	if len(changed) > 0 {
		fmt.Printf("  The database held older passwords for %s; they now match .env.credentials.\n", dbroles.RoleNames(changed))
	}
	fmt.Println("Applying migrations ...")
	if err := u.Migrate(); err != nil {
		return fmt.Errorf("migrate up: %w", err)
	}
	if _, err := os.Stat(filepath.Join(projDir, ".users.yml")); err == nil {
		if err := applyUsersYML(projDir); err != nil {
			return fmt.Errorf("users create: %w", err)
		}
	}
	if err := svc.LoadConfigAndConnect(ctx); err != nil {
		return fmt.Errorf("connect to the database: %w", err)
	}
	// As a server's install ends: no upgrade owns the site now, so a
	// read-only window still on is residue (STATBUS-209 ARM A).
	svc.ClearStaleReadOnlyWindowIfUnowned(ctx)
	fmt.Println("Starting the serving services ...")
	if err := svc.StartServingServices(ctx); err != nil {
		return fmt.Errorf("start the serving services: %w", err)
	}
	fmt.Println("Installing the upgrader ...")
	if _, err := installUpgraderUnit(projDir, true, bypass); err != nil {
		return err
	}
	release()
	released = true
	if bypass {
		fmt.Println("Installed: the site runs this version; the upgrader hands over to it as it exits.")
		return nil
	}
	if err := submitUpgraderAction(instance, "start", true); err != nil {
		return err
	}
	fmt.Println("Installed: the site runs this version and the upgrader is starting.")
	return nil
}
