package upgrade

import (
	"context"
	"fmt"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// workerWorkQuery reads the worker's unfinished top-level work in the queues a person waits for
// (recalculation and imports): what an upgrade's stop of the worker interrupts. The same rule as
// app/src/app/admin/upgrades/interrupted-work.ts, which Upgrade Now's confirmation shows (tbs0cr).
// A task's queue belongs to its command (worker.command_registry), as the worker_task view joins it.
const workerWorkQuery = `
SELECT t.command, COALESCE(t.process_start_at, t.created_at)
  FROM worker.tasks AS t
  JOIN worker.command_registry AS cr ON cr.command = t.command
 WHERE t.depth = 0
   AND t.state IN ('processing', 'waiting', 'interrupted')
   AND cr.queue IN ('analytics', 'import')
 ORDER BY 2`

// workerTask is one unfinished top-level task: its command and when it started.
type workerTask struct {
	command string
	started time.Time
}

// workerWorkNames names a top-level task's work for the upgrade log, as the confirmation does.
var workerWorkNames = map[string]string{
	"collect_changes": "recalculating statistical units and reports",
	"import_job":      "an import",
}

// interruptedWorkLine is the upgrade log's line about the worker's work as the upgrade stops it:
// what it interrupts and how long it had run, or that the worker was idle.
func interruptedWorkLine(tasks []workerTask, now time.Time) string {
	if len(tasks) == 0 {
		return "The worker was idle; the upgrade interrupts no work."
	}
	seen := map[string]bool{}
	var names []string
	earliest := tasks[0].started
	for _, t := range tasks {
		name := workerWorkNames[t.command]
		if name == "" {
			name = t.command
		}
		if !seen[name] {
			seen[name] = true
			names = append(names, name)
		}
		if t.started.Before(earliest) {
			earliest = t.started
		}
	}
	return fmt.Sprintf("Interrupting the worker's work: %s (running %s); it starts over after the upgrade.",
		strings.Join(names, " and "), readableRunTime(now.Sub(earliest)))
}

// readableRunTime is how long work has run, as a person reads it: 45 s, 12 min, 2 h 5 min.
func readableRunTime(d time.Duration) string {
	switch {
	case d < time.Minute:
		return fmt.Sprintf("%d s", int(d.Seconds()))
	case d < time.Hour:
		return fmt.Sprintf("%d min", int(d.Minutes()))
	default:
		return fmt.Sprintf("%d h %d min", int(d.Hours()), int(d.Minutes())%60)
	}
}

// readWorkerWork reads the unfinished top-level tasks on conn. A failed read returns the error;
// the caller reports it and goes on, because the upgrade never waits on the worker.
func readWorkerWork(ctx context.Context, conn *pgx.Conn) ([]workerTask, error) {
	rows, err := conn.Query(ctx, workerWorkQuery)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var tasks []workerTask
	for rows.Next() {
		var t workerTask
		if err := rows.Scan(&t.command, &t.started); err != nil {
			return nil, err
		}
		tasks = append(tasks, t)
	}
	return tasks, rows.Err()
}
