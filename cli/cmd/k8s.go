package cmd

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/k8s"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
	"github.com/statisticsnorway/statbus/cli/internal/registry"
)

var k8sNamespace string

var k8sCmd = &cobra.Command{
	Use:     "k8s",
	Short:   "The cluster team's part of a Kubernetes site (sb k8s cluster-setup)",
	GroupID: operationsGroupID,
	Long: `What a Kubernetes site needs that a server has no counterpart for:
cluster-setup, which the cluster team runs once before sb install --k8s.
The shared verbs (install, upgrade, support, ...) are the same commands as
on a server. See doc/kubernetes-install.md.`,
}

// sealSite renders the site configuration of the checkout projDir for
// namespace ns into the site repository repo, a step of sb install --k8s:
// ConfigMaps as JSON, Secrets encrypted with SOPS for the age recipient;
// an unchanged Secret keeps its ciphertext, so re-sealing is no Git change. recipient "" is the one in repo's
// .sops.yaml; version "" keeps the repository's commitShort, or takes
// COMMIT_SHORT of .env when it has none.
func sealSite(projDir, repo, recipient, version, ns string) error {
	if recipient == "" {
		r, err := k8s.SiteRecipient(repo)
		if err != nil {
			return fmt.Errorf("--age is required for a new site repository: %w", err)
		}
		recipient = r
	}
	objs, err := k8s.Render(context.Background(), projDir, ns)
	if err != nil {
		return err
	}
	fmt.Printf("Rendering the site configuration of %s\n", projDir)
	if err := k8s.Seal(repo, recipient, objs); err != nil {
		return err
	}
	if err := k8s.VendorChart(projDir, repo); err != nil {
		return err
	}
	pgrst, err := k8s.PostgrestImage(context.Background(), projDir)
	if err != nil {
		return err
	}
	if err := k8s.SetValue(repo, "postgrestImage", pgrst); err != nil {
		return err
	}
	if version == "" {
		if current, err := k8s.CommitShort(repo); err == nil {
			if err := sealUpgraderDigest(repo, current); err != nil {
				return err
			}
			fmt.Printf("Sealed %d objects into %s (version unchanged)\n", len(objs), repo)
			return nil
		}
		version, err = k8s.EnvCommitShort(projDir)
		if err != nil {
			return err
		}
	}
	if err := k8s.SetCommitShort(repo, version); err != nil {
		return err
	}
	if err := sealUpgraderDigest(repo, version); err != nil {
		return err
	}
	fmt.Printf("Sealed %d objects into %s, version %s\n", len(objs), repo, version)
	return nil
}

// sealUpgraderDigest names the statbus-upgrader image of version, by
// digest, as the image the site's upgrader pod runs (chart upgraderDigest):
// the frame that version was released with, resolved where releases are
// published; the site's registry mirror keeps that digest.
func sealUpgraderDigest(repo, version string) error {
	ref := k8s.UpgraderImage(k8s.ReleaseRegistry, version)
	digest, err := registry.ImageDigest(ref)
	if err != nil {
		return fmt.Errorf("the upgrader pod's image: %w", err)
	}
	return k8s.SetUpgraderDigest(repo, digest)
}

// The upgrader pod's settings, from the chart's environment
// (helm/statbus/templates/upgrader.yaml); useKubernetesRuntime reads the
// ones the chart sets at each start.
var (
	k8sUpgradeRepo     = os.Getenv("STATBUS_SITE_REPO")                 // site repository URL (ssh://...)
	k8sUpgradeGitOps   = envOr("STATBUS_GITOPS", "argocd")              // GitOps tool that applies the site repository: argocd or flux; in the upgrader pod the chart sets STATBUS_GITOPS from the site's gitops value (helm/statbus/templates/upgrader.yaml), not an operator input
	k8sUpgradeTimeout  = 20 * time.Minute                               // longest wait for the new version to be applied and migrated
	k8sUpgradeSiteURL  = os.Getenv("SITE_URL")                          // the site's public URL (maintenance page check)
	k8sUpgradeRegistry = envOr("STATBUS_REGISTRY", k8s.ReleaseRegistry) // registry of the StatBus images (chart value registry)
	k8sUpgradeDataDir  = "/var/lib/postgresql/data"                     // the db's data volume as mounted in the pod (pgdata/)
)

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

// k8sUpgrader builds the upgrader as the upgrader pod runs it: projDir,
// the Service's checkout ~/statbus on the home volume (its tmp/ holds the
// upgrade marker, as on a server), the data volume at k8sUpgradeDataDir,
// snapshots under $HOME as on a server, the site repository from the pod's
// environment, the target's chart fetched from the StatBus repository.
func k8sUpgrader(projDir string) (*k8s.Upgrade, error) {
	kube, err := kubeInCluster()
	if err != nil {
		return nil, err
	}
	var g k8s.GitOps
	switch k8sUpgradeGitOps {
	case "argocd":
		g = k8s.ArgoCD{Kube: kube, Namespace: "argocd", App: "statbus"}
	case "flux":
		g = k8s.Flux{Kube: kube, Namespace: "flux-system", GitRepo: "statbus-site", HelmRelease: "statbus"}
	default:
		return nil, fmt.Errorf("--gitops must be argocd or flux")
	}
	if k8sUpgradeRepo == "" {
		return nil, fmt.Errorf("--repo (or STATBUS_SITE_REPO) is required")
	}
	repoDir := filepath.Join(os.TempDir(), "site")
	return &k8s.Upgrade{
		Kube: kube, Namespace: k8sNamespace,
		Repo: k8sUpgradeRepo, RepoDir: repoDir,
		GitOps: g,
		Images: func(version string) []string {
			var images []string
			services := []string{"db", "app", "worker", "proxy"}
			if k8s.EgressProxyEnabled(repoDir) {
				services = append(services, "egress")
			}
			for _, svc := range services {
				images = append(images, fmt.Sprintf("%s/statbus-%s:%s", k8sUpgradeRegistry, svc, version))
			}
			// The upgrader pod's own image of that version, which the upgrade
			// moves to last (Runtime SettleUpgrader).
			return append(images, k8s.UpgraderImage(k8sUpgradeRegistry, version))
		},
		ProjDir: projDir, DataDir: k8sUpgradeDataDir, Home: os.Getenv("HOME"),
		SiteURL: k8sUpgradeSiteURL, ProxyAddr: "proxy:443",
		Timeout: k8sUpgradeTimeout, Log: os.Stdout,
		Registry: k8sUpgradeRegistry,
		// The server's step 11: the same migrate.Up, whose psql sessions
		// exempt themselves from the read-only window (migrate psqlEnv).
		Migrate: func() error { return migrate.Up(projDir, 0, true, true) },
		DB: func(ctx context.Context) (*pgx.Conn, error) {
			dsn, err := migrate.AdminConnStr(projDir)
			if err != nil {
				return nil, err
			}
			conn, err := pgx.Connect(ctx, dsn)
			if err != nil {
				return nil, err
			}
			// Exempt from the read-only window, as the server's sessions.
			if _, err := conn.Exec(ctx, "SET default_transaction_read_only = off"); err != nil {
				_ = conn.Close(ctx)
				return nil, err
			}
			return conn, nil
		},
	}, nil
}

// kubeInCluster is the pod's API client, a variable so a test outside a
// cluster can stand in for it.
var kubeInCluster = k8s.InCluster

func init() {
	k8sCmd.PersistentFlags().StringVarP(&k8sNamespace, "namespace", "n", "statbus", "Kubernetes namespace of the site")
	rootCmd.AddCommand(k8sCmd)
}
