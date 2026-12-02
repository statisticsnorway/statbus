/**
 * What an upgrade would interrupt (tbs0cr). An upgrade stops the worker, so a task it is running
 * rolls back and starts over after the upgrade. Upgrade Now names that work and asks the person to
 * confirm before it is thrown away; it never waits and never refuses.
 *
 * The work is the top-level tasks of the analytics and import queues that are not finished
 * (processing, waiting for children, or interrupted and due to rerun), from public.worker_task.
 * Maintenance tasks (cleanup, stuck-task detection) are housekeeping and not named.
 */

/** A top-level task as public.worker_task returns it, with the columns used here. */
export interface RunningWorkerTask {
  id: number;
  command: string;
  queue: string;
  state: string;
  process_start_at: string | null;
  created_at: string;
}

/** The worker's work an upgrade would interrupt, or null when it is idle. */
export interface InterruptedWork {
  /** What runs, in plain words, e.g. "recalculating statistical units and reports". */
  description: string;
  /** When the earliest of the running tasks started. */
  startedAt: Date;
}

/**
 * A top-level task's work in plain words. collect_changes is the parent of a whole recalculation,
 * so it is named for what it does to the person, not its internal step name.
 */
const TOP_LEVEL_WORK: Record<string, string> = {
  collect_changes: "recalculating statistical units and reports",
  import_job: "running an import",
};

/** The states of a top-level task whose work an upgrade would interrupt. */
export const UNFINISHED_TASK_STATES = [
  "processing",
  "waiting",
  "interrupted",
] as const;

/** The queues whose work a person waits for: recalculation and imports. */
export const USER_WORK_QUEUES = ["analytics", "import"] as const;

/** The work an upgrade would interrupt, read from the unfinished top-level tasks. */
export function interruptedWork(
  tasks: RunningWorkerTask[]
): InterruptedWork | null {
  const running = tasks.filter(
    (t) =>
      (UNFINISHED_TASK_STATES as readonly string[]).includes(t.state) &&
      (USER_WORK_QUEUES as readonly string[]).includes(t.queue)
  );
  if (running.length === 0) return null;
  const names = [
    ...new Set(running.map((t) => TOP_LEVEL_WORK[t.command] ?? t.command)),
  ];
  const starts = running.map(
    (t) => new Date(t.process_start_at ?? t.created_at)
  );
  return {
    description: names.join(" and "),
    startedAt: new Date(Math.min(...starts.map((d) => d.getTime()))),
  };
}

/** "13:51" today, else "27 Nov 13:51": when the interrupted work started. */
export function startedAtText(startedAt: Date, now: Date = new Date()): string {
  const time = startedAt.toLocaleTimeString("en-GB", {
    hour: "2-digit",
    minute: "2-digit",
  });
  if (startedAt.toDateString() === now.toDateString()) return time;
  const day = startedAt.toLocaleDateString("en-GB", {
    day: "numeric",
    month: "short",
  });
  return `${day} ${time}`;
}

/**
 * What the reset dialog says before the person confirms (pprqev). Reset stops the worker's running
 * work first (public.reset, worker.stop_work_for_reset): the running task rolls back and the import
 * or recalculation is discarded with the data it worked on.
 */
export function resetStopsWorkText(
  work: InterruptedWork,
  now: Date = new Date()
): string {
  return `The worker is ${work.description}, started ${startedAtText(work.startedAt, now)}. Reset stops it first, and that work is discarded with the data.`;
}
