package upgrade

import (
	"testing"
	"time"
)

// tbs0cr: the upgrade log names the work the worker's stop interrupts, or says it was idle.
func TestInterruptedWorkLine(t *testing.T) {
	now := time.Date(2026, 11, 28, 14, 19, 0, 0, time.UTC)
	cases := []struct {
		name  string
		tasks []workerTask
		want  string
	}{
		{"idle", nil, "The worker was idle; the upgrade interrupts no work."},
		{
			"recalculation",
			[]workerTask{{"collect_changes", now.Add(-28 * time.Minute)}},
			"Interrupting the worker's work: recalculating statistical units and reports (running 28 min); it starts over after the upgrade.",
		},
		{
			"recalculation and import, from the earliest start",
			[]workerTask{
				{"collect_changes", now.Add(-12 * time.Minute)},
				{"import_job", now.Add(-2*time.Hour - 5*time.Minute)},
				{"collect_changes", now.Add(-40 * time.Second)},
			},
			"Interrupting the worker's work: recalculating statistical units and reports and an import (running 2 h 5 min); it starts over after the upgrade.",
		},
		{
			"just started",
			[]workerTask{{"collect_changes", now.Add(-45 * time.Second)}},
			"Interrupting the worker's work: recalculating statistical units and reports (running 45 s); it starts over after the upgrade.",
		},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := interruptedWorkLine(c.tasks, now); got != c.want {
				t.Errorf("got  %q\nwant %q", got, c.want)
			}
		})
	}
}
