package cmd

import (
	"context"
	"os"

	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/dbsupervise"
)

var (
	dbSuperviseListen    string
	dbSuperviseBackupDir string
)

// dbSuperviseCmd is the db container's main process (postgres/docker-compose.yml
// and helm/statbus db.yaml run `sb db supervise -- start-postgres.sh`). It
// reads nothing from a project directory: everything comes from the
// container environment, so the freshness guard (which reads the checkout)
// does not apply to it.
var dbSuperviseCmd = &cobra.Command{
	Use:   "supervise -- <postgres command>...",
	Short: "Run PostgreSQL under sb, with snapshot and restore on request (db container)",
	Long: `Runs the given command (start-postgres.sh) as a child and keeps the
container alive while PostgreSQL is stopped for a snapshot or restore.

API on --listen, every request with "Authorization: Bearer $DB_SUPERVISOR_TOKEN":
  GET  /status    state (running, snapshotting, restoring) and the snapshot path
  POST /snapshot  fast-stop PostgreSQL, rsync PGDATA to <backup>/pre-upgrade-active, start
  POST /restore   fast-stop PostgreSQL, rsync the snapshot back over PGDATA, start

SIGTERM and SIGINT stop PostgreSQL with a fast shutdown. When PostgreSQL
exits on its own, the container exits with its exit code.`,
	Annotations: map[string]string{"freshness_probe": "true"},
	Args:        cobra.MinimumNArgs(1),
	Run: func(cmd *cobra.Command, args []string) {
		dataDir := os.Getenv("PGDATA")
		if dataDir == "" {
			dataDir = "/var/lib/postgresql/data"
		}
		s, err := dbsupervise.New(dbsupervise.Config{
			Command:   args,
			DataDir:   dataDir,
			BackupDir: dbSuperviseBackupDir,
			Listen:    dbSuperviseListen,
			Token:     os.Getenv("DB_SUPERVISOR_TOKEN"),
		})
		if err != nil {
			cmd.PrintErrln("sb db supervise:", err)
			os.Exit(2)
		}
		os.Exit(s.Run(context.Background()))
	},
}

func init() {
	dbSuperviseCmd.Flags().StringVar(&dbSuperviseListen, "listen", ":5480", "address of the snapshot/restore API (container network only)")
	dbSuperviseCmd.Flags().StringVar(&dbSuperviseBackupDir, "backup-dir", "/var/lib/postgresql/backup", "volume holding pre-upgrade snapshots")
	dbCmd.AddCommand(dbSuperviseCmd)
}
