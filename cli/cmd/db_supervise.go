package cmd

import (
	"context"
	"os"

	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/dbsupervise"
)

// dbSuperviseCmd is the db container's main process (postgres/docker-compose.yml
// and helm/statbus db.yaml run `sb db supervise -- start-postgres.sh`). It
// reads nothing from a project directory: everything comes from the
// container environment, so the freshness guard (which reads the checkout)
// does not apply to it.
var dbSuperviseCmd = &cobra.Command{
	Use:   "supervise -- <postgres command>...",
	Short: "Run PostgreSQL under sb (db container)",
	Long: `Runs the given command (start-postgres.sh) as a child. SIGTERM and SIGINT
stop PostgreSQL with a fast shutdown. When PostgreSQL exits on its own,
the container exits with its exit code.`,
	Annotations: map[string]string{"freshness_probe": "true"},
	Args:        cobra.MinimumNArgs(1),
	Run: func(cmd *cobra.Command, args []string) {
		s, err := dbsupervise.New(dbsupervise.Config{Command: args})
		if err != nil {
			cmd.PrintErrln("sb db supervise:", err)
			os.Exit(2)
		}
		os.Exit(s.Run(context.Background()))
	},
}

func init() {
	dbCmd.AddCommand(dbSuperviseCmd)
}
