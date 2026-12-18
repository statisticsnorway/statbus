package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/k8s"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
	"github.com/statisticsnorway/statbus/cli/internal/registry"
)

var k8sNamespace string

var k8sCmd = &cobra.Command{
	Use:     "k8s",
	Short:   "Kubernetes wiring with no server counterpart (sb install --k8s runs it)",
	GroupID: operationsGroupID,
	Long: `The steps of a Kubernetes site that a server has no counterpart for:
render, seal, apply and grants. sb install --k8s runs them in order; the
shared verbs (install, upgrade, support, ...) are the same commands as on a
server. The cluster runs the same images and the same generated
configuration as Docker Compose: ./sb config generate writes .env,
.env.credentials and caddy/config/, and these turn them into the Secrets
and ConfigMaps the chart reads. See doc/kubernetes-install.md.`,
}

var k8sRenderCmd = &cobra.Command{
	Use:   "render <dir>",
	Short: "Write the chart's Secrets and ConfigMaps for this site to <dir>",
	Long: `Writes one Kubernetes manifest per object to <dir> (mode 0600):
statbus-env-<service> Secrets holding exactly the environment Docker Compose
gives each service, statbus-project-files (what sb reads in the migrate
Job), and ConfigMaps for the Caddy, postgres and maintenance files.
Secrets are unencrypted: commit them only through ./sb k8s seal.`,
	Args: cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		objs, err := k8s.Render(context.Background(), config.ProjectDir(), k8sNamespace)
		if err != nil {
			return err
		}
		if err := k8s.Write(args[0], objs); err != nil {
			return err
		}
		fmt.Printf("Wrote %d objects for namespace %s to %s\n", len(objs), k8sNamespace, args[0])
		return nil
	},
}

var (
	k8sAgeRecipient string
	k8sVersion      string
)

var k8sSealCmd = &cobra.Command{
	Use:   "seal <site-repo>",
	Short: "Render this site's objects into the site repository, Secrets SOPS-encrypted",
	Long: `Renders like ./sb k8s render and writes the objects into the site
repository: ConfigMaps as JSON, Secrets encrypted with SOPS for the age
recipient (--age, or the one already in <site-repo>/.sops.yaml). An unchanged
Secret keeps its ciphertext, so re-sealing is no Git change. --version sets
commitShort in values-site.yaml (default: COMMIT_SHORT of .env when the file
has none). Commit and push the repository yourself.`,
	Args: cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		return sealSite(config.ProjectDir(), args[0], k8sAgeRecipient, k8sVersion, k8sNamespace)
	},
}

// sealSite renders the site configuration of the checkout projDir for
// namespace ns into the site repository repo: sb k8s seal, which sb
// install --k8s runs as a step. recipient "" is the one in repo's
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

var k8sApplyCmd = &cobra.Command{
	Use:   "apply <site-repo>",
	Short: "Decrypt the site repository's objects and apply them to the cluster",
	Long: `Decrypts the site repository's Secrets with the age key sops finds
(SOPS_AGE_KEY_FILE) and applies every object with kubectl to the current
kubeconfig context. The plaintext only passes through memory and kubectl's
stdin. The chart itself is deployed by the GitOps tool (Argo CD or Flux)
from the same repository.`,
	Args: cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		objs, err := k8s.Unseal(args[0])
		if err != nil {
			return err
		}
		if err := k8s.Apply(k8sNamespace, objs); err != nil {
			return err
		}
		fmt.Printf("Applied %d objects to namespace %s\n", len(objs), k8sNamespace)
		return nil
	},
}

// The upgrader pod's settings, from the chart's environment
// (helm/statbus/templates/upgrader.yaml); useKubernetesRuntime reads the
// ones the chart sets at each start.
var (
	k8sUpgradeRepo     = os.Getenv("STATBUS_SITE_REPO")                 // site repository URL (ssh://...)
	k8sUpgradeGitOps   = envOr("STATBUS_GITOPS", "argocd")              // GitOps tool that applies the site repository: argocd or flux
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

// k8sUpgrader builds the upgrader as the upgrader pod runs it: project
// directory the checkout ~/statbus on the home volume (its tmp/ holds the
// upgrade marker, as on a server), the data volume at k8sUpgradeDataDir,
// snapshots under $HOME as on a server, the site repository from the pod's
// environment, the target's chart fetched from the StatBus repository.
func k8sUpgrader() (*k8s.Upgrade, error) {
	kube, err := k8s.InCluster()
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
	projDir, err := os.Getwd()
	if err != nil {
		return nil, err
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
		Maint:   k8s.Maintenance{Kube: kube, Namespace: k8sNamespace, SiteURL: k8sUpgradeSiteURL, ProxyAddr: "proxy:443"},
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

var (
	k8sGrantsGitOps string
	k8sGrantsOut    string
)

var k8sGrantsCmd = &cobra.Command{
	Use:   "grants",
	Short: "Install the upgrader's grant in the GitOps namespace, or write it for the cluster admin",
	Long: `The upgrader asks the GitOps tool to read the site repository after each
push and ends a stuck sync; that needs get and patch on the site's GitOps
objects, in the tool's namespace (argocd or flux-system). When the current
credentials may create Roles and RoleBindings there (kubectl auth can-i),
the grant is applied. Otherwise it is written to --out for the cluster
administrator; upgrades work without it, waiting for the tool's own poll.
On Argo CD it also checks the global sync timeout.`,
	Args: cobra.NoArgs,
	RunE: func(cmd *cobra.Command, args []string) error {
		return grantUpgrader(k8sGrantsGitOps, k8sNamespace, k8sGrantsOut)
	},
}

// grantUpgrader installs the upgrader's grant on the site's GitOps object
// (tool gitops, site namespace ns), or writes it to out for the cluster
// administrator: sb k8s grants, which sb install --k8s runs as a step.
func grantUpgrader(gitops, ns, out string) error {
	grant, err := k8s.Grant(gitops, ns)
	if err != nil {
		return err
	}
	canI := func(verb, res, ns string) (bool, error) {
		out, err := exec.Command("kubectl", "auth", "can-i", verb, res, "-n", ns).Output()
		ans := strings.TrimSpace(string(out))
		if ans == "yes" || ans == "no" {
			return ans == "yes", nil
		}
		return false, err
	}
	action, err := k8s.DecideGrant(gitops, canI)
	if err != nil {
		return err
	}
	if action == k8s.GrantApply {
		c := exec.Command("kubectl", "apply", "-f", "-")
		c.Stdin, c.Stdout, c.Stderr = bytes.NewReader(grant), os.Stdout, os.Stderr
		if err := c.Run(); err != nil {
			return fmt.Errorf("apply the grant: %w", err)
		}
	} else {
		if err := os.WriteFile(out, grant, 0644); err != nil {
			return err
		}
		toolNS, _ := k8s.GitOpsNamespace(gitops)
		fmt.Printf("You may not create Roles in namespace %s. Give this to the cluster admin: %s\n", toolNS, out)
		fmt.Println("(kubectl apply -f " + out + "). Until then upgrades wait for the GitOps tool's own poll.")
	}
	if gitops == "argocd" {
		// A fresh install's ConfigMap has no data at all; that reads as unset.
		data, err := exec.Command("kubectl", "-n", "argocd", "get", "configmap", "argocd-cmd-params-cm", "-o", "json").Output()
		var cm struct {
			Data map[string]string `json:"data"`
		}
		if err == nil {
			err = json.Unmarshal(data, &cm)
		}
		v := strings.TrimSpace(cm.Data[k8s.ArgoSyncTimeoutKey])
		if advice := k8s.ArgoSyncTimeoutAdvice(v, err == nil); advice != "" {
			fmt.Println(advice)
		} else {
			fmt.Printf("Argo CD sync timeout: %s s\n", v)
		}
	}
	return nil
}

func init() {
	k8sGrantsCmd.Flags().StringVar(&k8sGrantsGitOps, "gitops", "argocd", "GitOps tool: argocd or flux")
	k8sGrantsCmd.Flags().StringVar(&k8sGrantsOut, "out", "statbus-upgrader-grant.yaml", "where the grant is written when it cannot be applied")
	k8sCmd.AddCommand(k8sGrantsCmd)
}

func init() {
	k8sCmd.PersistentFlags().StringVarP(&k8sNamespace, "namespace", "n", "statbus", "Kubernetes namespace of the site")
	k8sSealCmd.Flags().StringVar(&k8sAgeRecipient, "age", "", "age public key (age1...) the Secrets are encrypted for")
	k8sSealCmd.Flags().StringVar(&k8sVersion, "version", "", "commitShort to run (images ghcr.io/statisticsnorway/statbus-*:<version>)")
	k8sCmd.AddCommand(k8sRenderCmd, k8sSealCmd, k8sApplyCmd)
	rootCmd.AddCommand(k8sCmd)
}
