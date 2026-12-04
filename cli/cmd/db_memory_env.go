package cmd

import (
	"fmt"

	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/config"
)

// dbMemoryEnvCmd prints the PostgreSQL memory settings for a memory limit as
// shell exports. The Kubernetes db pod runs
// `mem=$(sb db memory-env "$DB_MEM_LIMIT") && eval "$mem"` before start-postgres.sh, with
// DB_MEM_LIMIT from chart value db.memory, the same number as the pod's
// memory limit (helm/statbus/templates/db.yaml).
var dbMemoryEnvCmd = &cobra.Command{
	Use:   "memory-env LIMIT",
	Short: "Print PostgreSQL memory settings for a memory limit (e.g. 8G) as shell exports",
	Args:  cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		env, err := config.DbMemoryEnv(args[0])
		if err != nil {
			return err
		}
		for _, kv := range env {
			if _, err := fmt.Fprintf(cmd.OutOrStdout(), "export %s='%s'\n", kv[0], kv[1]); err != nil {
				return err
			}
		}
		return nil
	},
}

func init() {
	dbCmd.AddCommand(dbMemoryEnvCmd)
}
