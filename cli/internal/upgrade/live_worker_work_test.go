//go:build livedb

package upgrade

import (
	"context"
	"testing"
	"time"
)

// s7bczn: readWorkerWork reads the worker's unfinished top-level work in the
// analytics and import queues, the queue coming from worker.command_registry
// as in public.worker_task. A processing collect_changes task is returned.
func TestReadWorkerWorkReturnsProcessingAnalyticsTask(t *testing.T) {
	projDir := findProjDir(t)
	d := NewService(projDir, false, "test", "")
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	if err := d.loadConfig(); err != nil {
		t.Fatal(err)
	}
	if err := d.connect(ctx); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(d.Close)

	var id int64
	if err := d.queryConn.QueryRow(ctx, `INSERT INTO worker.tasks (command, payload, state, process_start_at, depth)
		VALUES ('collect_changes', '{"command":"collect_changes"}', 'processing', now() - interval '5 minutes', 0)
		RETURNING id`).Scan(&id); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := d.queryConn.Exec(context.Background(), `DELETE FROM worker.tasks WHERE id = $1`, id); err != nil {
			t.Error(err)
		}
	})

	tasks, err := readWorkerWork(ctx, d.queryConn)
	if err != nil {
		t.Fatalf("readWorkerWork: %v", err)
	}
	found := false
	for _, task := range tasks {
		if task.command == "collect_changes" {
			found = true
		}
	}
	if !found {
		t.Fatalf("readWorkerWork returned %v, want the processing collect_changes task", tasks)
	}
	if line := interruptedWorkLine(tasks, time.Now()); line == "The worker was idle; the upgrade interrupts no work." {
		t.Fatalf("interruptedWorkLine says idle with a processing task: %q", line)
	}
}
