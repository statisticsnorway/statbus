package cmd

import (
	"context"
	"fmt"

	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/k8s"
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

func init() {
	k8sCmd.PersistentFlags().StringVarP(&k8sNamespace, "namespace", "n", "statbus", "Kubernetes namespace of the site")
	k8sSealCmd.Flags().StringVar(&k8sAgeRecipient, "age", "", "age public key (age1...) the Secrets are encrypted for")
	k8sSealCmd.Flags().StringVar(&k8sVersion, "version", "", "commitShort to run (images ghcr.io/statisticsnorway/statbus-*:<version>)")
	k8sCmd.AddCommand(k8sRenderCmd, k8sSealCmd, k8sApplyCmd)
	rootCmd.AddCommand(k8sCmd)
}
