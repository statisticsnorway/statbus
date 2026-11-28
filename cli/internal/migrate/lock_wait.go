package migrate

import (
	"fmt"
	"io"
	"strings"
	"time"
)

// lockWaitReportInterval is how often a migrate up waiting for the migrate_up advisory lock says
// what it waits for (skvfnn).
const lockWaitReportInterval = 30 * time.Second

// lockHoldersSQL names who holds the migrate_up advisory lock: the worker's running tasks (each
// task holds it shared from claim to commit, see worker.process_tasks) and any other migrate up
// (session application_name 'statbus-migrate-<pid>', set in acquireAdvisoryLock). One line each:
// kind|name|elapsed seconds.
const lockHoldersSQL = `
SELECT 'task', format('%s (task %s)', t.command, t.id),
       floor(EXTRACT(EPOCH FROM clock_timestamp() - t.process_start_at))::bigint
  FROM worker.tasks AS t
 WHERE t.state = 'processing'
UNION ALL
SELECT 'migrate', a.application_name,
       floor(EXTRACT(EPOCH FROM clock_timestamp() - a.backend_start))::bigint
  FROM pg_locks AS l
  JOIN pg_stat_activity AS a ON a.pid = l.pid
 WHERE l.locktype = 'advisory' AND l.objid = hashtext('migrate_up')::oid
   AND l.mode = 'ExclusiveLock' AND l.granted
ORDER BY 1, 3 DESC`

// lockHoldersFn reads lockHoldersSQL's rows; a seam for the unit test.
var lockHoldersFn = func(projDir string) (string, error) {
	return runPsql(projDir, lockHoldersSQL, "-t", "-A")
}

// lockWaitMessage turns lockHoldersSQL's rows into the line migrate up prints while it waits.
func lockWaitMessage(rows string, waited time.Duration) string {
	var holders []string
	for _, line := range strings.Split(strings.TrimSpace(rows), "\n") {
		parts := strings.Split(strings.TrimSpace(line), "|")
		if len(parts) != 3 {
			continue
		}
		switch parts[0] {
		case "task":
			holders = append(holders, fmt.Sprintf("worker task %s, running %ss", parts[1], parts[2]))
		case "migrate":
			holders = append(holders, fmt.Sprintf("another migrate up (%s), started %ss ago", parts[1], parts[2]))
		}
	}
	if len(holders) == 0 {
		holders = []string{"a holder that has just finished"}
	}
	return fmt.Sprintf("Waiting %s for the migrate lock, held by: %s. Ctrl-C applies nothing; ./sb migrate up --now stops the worker instead of waiting.",
		waited.Round(time.Second), strings.Join(holders, "; "))
}

// reportLockWait prints lockWaitMessage every interval until the returned stop is called.
func reportLockWait(projDir string, out io.Writer, interval time.Duration) (stop func()) {
	done := make(chan struct{})
	finished := make(chan struct{})
	start := time.Now()
	go func() {
		defer close(finished)
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-done:
				return
			case <-ticker.C:
				rows, err := lockHoldersFn(projDir)
				if err != nil {
					// Best-effort progress line: a failed write to the operator's terminal must not stop the wait.
					_, _ = fmt.Fprintf(out, "Waiting %s for the migrate lock (could not read its holders: %v)\n", time.Since(start).Round(time.Second), err)
					continue
				}
				_, _ = fmt.Fprintln(out, lockWaitMessage(rows, time.Since(start)))
			}
		}
	}()
	return func() {
		close(done)
		<-finished
	}
}
