package cmd

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/k8s"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

var k8sNamespace string

var k8sCmd = &cobra.Command{
	Use:     "k8s",
	Short:   "Run StatBus on Kubernetes (Helm chart helm/statbus)",
	GroupID: operationsGroupID,
	Long: `Kubernetes support (task 3rpv14). The cluster runs the same images and
the same generated configuration as Docker Compose: ./sb config generate
writes .env, .env.credentials and caddy/config/, and ./sb k8s render turns
them into the Secrets and ConfigMaps the chart reads. See
doc/kubernetes-install.md.`,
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
		repo := args[0]
		recipient := k8sAgeRecipient
		if recipient == "" {
			r, err := k8s.SiteRecipient(repo)
			if err != nil {
				return fmt.Errorf("--age is required for a new site repository: %w", err)
			}
			recipient = r
		}
		projDir := config.ProjectDir()
		objs, err := k8s.Render(context.Background(), projDir, k8sNamespace)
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
		version := k8sVersion
		if version == "" {
			if _, err := k8s.CommitShort(repo); err == nil {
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
		fmt.Printf("Sealed %d objects into %s, version %s\n", len(objs), repo, version)
		return nil
	},
}

var k8sApplyCmd = &cobra.Command{
	Use:   "apply <site-repo>",
	Short: "Decrypt the site repository's objects and apply them to the cluster",
	Long: `Decrypts the site repository's Secrets with the age key sops finds
(SOPS_AGE_KEY_FILE) and applies every object with kubectl to the current
kubeconfig context. The plaintext only passes through memory and kubectl's
stdin. The chart itself is deployed by the GitOps tool (Argo CD or Flux)
from the same repository, or by ./sb k8s helm for a cluster without one.`,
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

var (
	k8sUpgradeRepo     string
	k8sUpgradeGitOps   string
	k8sUpgradeTimeout  time.Duration
	k8sUpgradeSiteURL  string
	k8sUpgradeRegistry string
	k8sUpgradeSource   string
	k8sUpgradeDataDir  string
)

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

// k8sUpgrader builds the upgrader as the upgrader pod runs it: project
// directory /statbus (its tmp/ is the data volume's statbus-tmp/, holding the
// upgrade marker), the data volume at --data-dir, snapshots under $HOME as on
// a server, the site repository from the pod's environment, the target's
// chart fetched from the StatBus repository.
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
			return images
		},
		ProjDir: projDir, DataDir: k8sUpgradeDataDir, Home: os.Getenv("HOME"),
		Maint:   k8s.Maintenance{Kube: kube, Namespace: k8sNamespace, SiteURL: k8sUpgradeSiteURL, ProxyAddr: "proxy:443"},
		Timeout: k8sUpgradeTimeout, Log: os.Stdout,
		ChartFrom: func(version, dir string) error { return k8s.FetchChart(k8sUpgradeSource, version, dir) },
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
				conn.Close(ctx)
				return nil, err
			}
			return conn, nil
		},
	}, nil
}

// k8sInstallStep brings the database up to this image's version when no
// upgrade is in progress, as sb install does on a server: on a new site the
// first upgrader pod applies every migration and creates the first users;
// on a running site nothing is pending and it only checks.
func k8sInstallStep(u *k8s.Upgrade) error {
	if f, err := upgrade.ReadFlagFile(u.ProjDir); err != nil || f != nil {
		return err
	}
	deadline := time.Now().Add(30 * time.Minute)
	for {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		conn, err := u.DB(ctx)
		if err == nil {
			inFlight, qerr := upgradeInFlight(ctx, conn)
			conn.Close(ctx)
			cancel()
			if qerr != nil {
				return fmt.Errorf("check for an upgrade in flight: %w", qerr)
			}
			if inFlight != "" {
				// The service's recovery owns this state (as with a marker):
				// migrating or creating users here would write into it.
				fmt.Printf("Install step skipped: %s; the upgrade service recovers it\n", inFlight)
				return nil
			}
			break
		}
		cancel()
		if time.Now().After(deadline) {
			return fmt.Errorf("database not reachable within 30m: %w", err)
		}
		time.Sleep(5 * time.Second)
	}
	if err := u.Migrate(); err != nil {
		return err
	}
	if _, err := os.Stat(filepath.Join(u.ProjDir, ".users.yml")); err == nil {
		if err := applyUsersYML(u.ProjDir); err != nil {
			return fmt.Errorf("users create: %w", err)
		}
	}
	fmt.Println("Database at this version (migrate up done)")
	return nil
}

var k8sUpgraderServeCmd = &cobra.Command{
	Use:   "upgrader-serve",
	Short: "The upgrader pod's main process: finish any interrupted upgrade, then wait",
	Long: `The upgrader pod runs this. At start it finishes an upgrade or rollback
an earlier upgrader pod recorded on the backup volume (the upgrade commit
replaces the upgrader pod, so this is how every upgrade ends). Then it
waits; upgrades run through sb upgrade service.`,
	Annotations: map[string]string{"freshness_probe": "true"},
	Args:        cobra.NoArgs,
	RunE: func(cmd *cobra.Command, args []string) error {
		u, err := k8sUpgrader()
		if err != nil {
			return err
		}
		if err := u.Resume(); err != nil {
			// Logged, not fatal: a restart loop would not finish it
			// either. The operator reads the log and re-runs.
			fmt.Fprintf(os.Stderr, "Resuming the upgrade failed: %v\n", err)
		} else if err := k8sInstallStep(u); err != nil {
			fmt.Fprintf(os.Stderr, "Install step failed: %v\n", err)
		}
		fmt.Println("Upgrader ready")
		// Idle until the pod stops; upgrades run in `kubectl exec` beside it.
		sig := make(chan os.Signal, 1)
		signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
		<-sig
		return nil
	},
}

func init() {
	for _, c := range []*cobra.Command{k8sUpgraderServeCmd} {
		f := c.Flags()
		f.StringVar(&k8sUpgradeRepo, "repo", os.Getenv("STATBUS_SITE_REPO"), "site repository URL (ssh://...)")
		f.StringVar(&k8sUpgradeGitOps, "gitops", envOr("STATBUS_GITOPS", "argocd"), "GitOps tool that applies the site repository: argocd or flux")
		f.DurationVar(&k8sUpgradeTimeout, "timeout", 20*time.Minute, "longest wait for the new version to be applied and migrated")
		f.StringVar(&k8sUpgradeSiteURL, "site-url", os.Getenv("SITE_URL"), "the site's public URL (maintenance page check)")
		f.StringVar(&k8sUpgradeRegistry, "registry", envOr("STATBUS_REGISTRY", "ghcr.io/statisticsnorway"), "registry of the StatBus images (the chart value registry, passed as STATBUS_REGISTRY)")
		f.StringVar(&k8sUpgradeSource, "source", "https://codeload.github.com/statisticsnorway/statbus/tar.gz", "where the chart of a version is fetched: <source>/<version> is a tar.gz of the StatBus repository")
		f.StringVar(&k8sUpgradeDataDir, "data-dir", "/var/lib/postgresql/data", "the db's data volume as mounted in this pod (pgdata/ and statbus-tmp/)")
	}
	k8sCmd.AddCommand(k8sUpgraderServeCmd)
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
		grant, err := k8s.Grant(k8sGrantsGitOps, k8sNamespace)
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
		action, err := k8s.DecideGrant(k8sGrantsGitOps, canI)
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
			if err := os.WriteFile(k8sGrantsOut, grant, 0644); err != nil {
				return err
			}
			ns, _ := k8s.GitOpsNamespace(k8sGrantsGitOps)
			fmt.Printf("You may not create Roles in namespace %s. Give this to the cluster admin: %s\n", ns, k8sGrantsOut)
			fmt.Println("(kubectl apply -f " + k8sGrantsOut + "). Until then upgrades wait for the GitOps tool's own poll.")
		}
		if k8sGrantsGitOps == "argocd" {
			// A fresh install's ConfigMap has no data at all; that reads as unset.
			out, err := exec.Command("kubectl", "-n", "argocd", "get", "configmap", "argocd-cmd-params-cm", "-o", "json").Output()
			var cm struct {
				Data map[string]string `json:"data"`
			}
			if err == nil {
				err = json.Unmarshal(out, &cm)
			}
			v := strings.TrimSpace(cm.Data[k8s.ArgoSyncTimeoutKey])
			if advice := k8s.ArgoSyncTimeoutAdvice(v, err == nil); advice != "" {
				fmt.Println(advice)
			} else {
				fmt.Printf("Argo CD sync timeout: %s s\n", v)
			}
		}
		return nil
	},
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

// upgradeInFlight names the upgrade the database shows in flight (a row
// in_progress, or the read-only upgrade window on), "" when there is none
// or the upgrade table does not exist yet (a new site).
func upgradeInFlight(ctx context.Context, conn *pgx.Conn) (string, error) {
	var readOnly, hasTable bool
	if err := conn.QueryRow(ctx, `SELECT EXISTS (
	    SELECT 1 FROM pg_db_role_setting s JOIN pg_database d ON d.oid = s.setdatabase
	     WHERE d.datname = current_database() AND s.setrole = 0
	       AND 'default_transaction_read_only=on' = ANY(s.setconfig)),
	  to_regclass('public.upgrade') IS NOT NULL`).Scan(&readOnly, &hasTable); err != nil {
		return "", err
	}
	if hasTable {
		var id int
		var sha string
		err := conn.QueryRow(ctx, `SELECT id, left(commit_sha, 8) FROM public.upgrade WHERE state = 'in_progress' ORDER BY id LIMIT 1`).Scan(&id, &sha)
		if err == nil {
			return fmt.Sprintf("upgrade %d to %s is in progress", id, sha), nil
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			return "", err
		}
	}
	if readOnly {
		return "the database is in the read-only upgrade window", nil
	}
	return "", nil
}
