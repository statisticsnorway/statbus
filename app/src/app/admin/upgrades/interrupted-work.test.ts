// tbs0cr: Upgrade Now names the work an upgrade would interrupt, from the unfinished top-level
// tasks of the analytics and import queues, and says nothing when the worker is idle.
import {
  interruptedWork,
  resetStopsWorkText,
  startedAtText,
  type RunningWorkerTask,
} from "./interrupted-work";

const task = (over: Partial<RunningWorkerTask>): RunningWorkerTask => ({
  id: 1,
  command: "collect_changes",
  queue: "analytics",
  state: "waiting",
  process_start_at: "2026-11-28T13:51:19Z",
  created_at: "2026-11-28T13:51:18Z",
  ...over,
});

describe("interruptedWork", () => {
  it("a recalculation in progress is named, with when it started", () => {
    const work = interruptedWork([task({})]);
    expect(work?.description).toBe(
      "recalculating statistical units and reports"
    );
    expect(work?.startedAt.toISOString()).toBe("2026-11-28T13:51:19.000Z");
  });

  it("an idle worker interrupts nothing, whatever maintenance tasks wait", () => {
    expect(interruptedWork([])).toBeNull();
    expect(
      interruptedWork([
        task({
          command: "task_cleanup",
          queue: "maintenance",
          state: "pending",
        }),
        task({ state: "completed" }),
        task({ state: "pending" }),
      ])
    ).toBeNull();
  });

  it("a recalculation and an import together are both named, from the earliest start", () => {
    const work = interruptedWork([
      task({ id: 2, process_start_at: "2026-11-28T14:05:00Z" }),
      task({
        id: 3,
        command: "import_job",
        queue: "import",
        state: "processing",
        process_start_at: "2026-11-28T13:40:00Z",
      }),
    ]);
    expect(work?.description).toBe(
      "recalculating statistical units and reports and running an import"
    );
    expect(work?.startedAt.toISOString()).toBe("2026-11-28T13:40:00.000Z");
  });

  it("an interrupted task due to rerun counts as work, from when it was created", () => {
    const work = interruptedWork([
      task({ state: "interrupted", process_start_at: null }),
    ]);
    expect(work?.startedAt.toISOString()).toBe("2026-11-28T13:51:18.000Z");
  });
});

describe("startedAtText", () => {
  it("shows the time alone today, and the day before it otherwise", () => {
    const now = new Date(2026, 10, 28, 15, 0);
    expect(startedAtText(new Date(2026, 10, 28, 13, 51), now)).toBe("13:51");
    expect(startedAtText(new Date(2026, 10, 27, 23, 5), now)).toBe(
      "27 Nov 23:05"
    );
  });
});

describe("resetStopsWorkText", () => {
  it("names the work reset stops, and that it is discarded", () => {
    const now = new Date("2026-11-28T15:00:00Z");
    const work = interruptedWork([
      task({}),
      task({
        id: 2,
        command: "import_job",
        queue: "import",
        state: "processing",
      }),
    ]);
    expect(work).not.toBeNull();
    expect(resetStopsWorkText(work!, now)).toBe(
      `The worker is recalculating statistical units and reports and running an import, started ${startedAtText(work!.startedAt, now)}. Reset stops it first, and that work is discarded with the data.`
    );
  });
});
