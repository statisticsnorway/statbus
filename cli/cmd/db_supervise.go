package cmd

import (
	"context"
	"os"

	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/dbsupervise"
)

var dbSuperviseBackupDir string

// dbSuperviseCmd is the db container's main process (postgres/docker-compose.yml
// and helm/statbus db.yaml run `sb db supervise -- start-postgres.sh`). It
// reads nothing from a project directory: everything comes from the
// container environment, so the freshness guard (which reads the checkout)
// does not apply to it.
var dbSuperviseCmd = &cobra.Command{
	Use:   "supervise -- <postgres command>...",
	Short: "Run PostgreSQL under sb, stopped while the upgrader holds it (db container)",
	Long: `Runs the given command (start-postgres.sh) as a child and keeps the
container alive while PostgreSQL is stopped for an upgrade.

The upgrader mounts the same backup volume. It creates <backup-dir>/hold to
have PostgreSQL stopped; the supervisor answers with <backup-dir>/held once
it is. The upgrader then copies the data directory itself (snapshot or
restore) and removes hold; the supervisor starts PostgreSQL again. A hold
set when the container starts keeps PostgreSQL stopped until it is removed.

SIGTERM and SIGINT stop PostgreSQL with a fast shutdown. When PostgreSQL
exits on its own, the container exits with its exit code.`,
	Annotations: map[string]string{"freshness_probe": "true"},
	Args:        cobra.MinimumNArgs(1),
	Run: func(cmd *cobra.Command, args []string) {
		s, err := dbsupervise.New(dbsupervise.Config{Command: args, BackupDir: dbSuperviseBackupDir})
		if err != nil {
			cmd.PrintErrln("sb db supervise:", err)
			os.Exit(2)
		}
		os.Exit(s.Run(context.Background()))
	},
}

func init() {
	dbSuperviseCmd.Flags().StringVar(&dbSuperviseBackupDir, "backup-dir", "/var/lib/postgresql/backup", "volume shared with the upgrader: hold file and pre-upgrade snapshots")
	dbCmd.AddCommand(dbSuperviseCmd)
}
