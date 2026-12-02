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

func init() {
	k8sCmd.PersistentFlags().StringVarP(&k8sNamespace, "namespace", "n", "statbus", "Kubernetes namespace of the site")
	k8sCmd.AddCommand(k8sRenderCmd)
	rootCmd.AddCommand(k8sCmd)
}
