package migrate

import (
	"fmt"

	"github.com/statisticsnorway/statbus/cli/internal/compose"
)

// workerApplicationName is the application_name the worker's database sessions carry
// (cli/src/worker.cr: @config.connection_string("worker")).
const workerApplicationName = "worker"

// terminateWorkerSessionsSQL ends the worker's database sessions. A stopped worker's backend keeps
// running its SQL until it ends, still holding the shared migrate_up lock of its running task;
// ending it rolls the task back and the worker's startup reruns it (reset_abandoned_processing_tasks).
// It counts the sessions it ended. A session listed in pg_stat_activity may have ended on its own as
// the worker container stopped (the listing is a snapshot); pg_terminate_backend returns false for
// it, which is the state sought, so its "is not a PostgreSQL backend process" warning is below
// quietWorkerTerminationSQL's message level and it is not counted.
const terminateWorkerSessionsSQL = `SELECT count(*) FILTER (WHERE ended)
  FROM (SELECT pg_terminate_backend(pid) AS ended
          FROM pg_stat_activity
         WHERE application_name = '` + workerApplicationName + `' AND datname = current_database()
           AND pid <> pg_backend_pid()) AS terminated`

// quietWorkerTerminationSQL precedes terminateWorkerSessionsSQL in its session (see there).
const quietWorkerTerminationSQL = `SET client_min_messages = error`

// StopWorkerForMigrate serves ./sb migrate up --now: it stops the worker container as the upgrade
// does and ends its remaining database sessions, so migrate up takes its lock without waiting for
// the running task. It returns the services to start again with StartWorkerAfterMigrate.
func StopWorkerForMigrate(projDir string) ([]string, error) {
	fmt.Println("Stopping the worker so migrations need not wait for its running task ...")
	stopped, err := compose.QuiesceServices(projDir, []string{"worker"})
	if err != nil {
		return stopped, fmt.Errorf("stop the worker: %w", err)
	}
	out, err := runPsql(projDir, quietWorkerTerminationSQL+";\n"+terminateWorkerSessionsSQL+";\n", "-q", "-t", "-A")
	if err != nil {
		return stopped, fmt.Errorf("end the worker's database sessions: %w", err)
	}
	fmt.Printf("Stopping the worker ... ok (%s database sessions ended; an interrupted task reruns when the worker starts)\n", trimmed(out))
	return stopped, nil
}

// StartWorkerAfterMigrate starts the services StopWorkerForMigrate stopped.
func StartWorkerAfterMigrate(projDir string, stopped []string) error {
	if len(stopped) == 0 {
		return nil
	}
	fmt.Println("Starting the worker again ...")
	return compose.ResumeServices(projDir, stopped)
}

func trimmed(s string) string {
	for len(s) > 0 && (s[len(s)-1] == '\n' || s[len(s)-1] == ' ') {
		s = s[:len(s)-1]
	}
	return s
}
