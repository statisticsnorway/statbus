/**
 * Stopping an import job (hzxry8). public.import_job_stop ends the worker's running step for the
 * job at once (its current batch rolls back), removes its queued steps and marks it stopped with
 * who stopped it. Rows of batches already committed stay; the person undoes them by reset or a new
 * import. A job can be stopped until it ends: finished, failed or stopped.
 */
import type { Enums } from "@/lib/database.types";

type ImportJobState = Enums<"import_job_state">;

/** The final states: a job in one of them has nothing left to stop. */
const FINAL_STATES: readonly ImportJobState[] = [
  "finished",
  "failed",
  "stopped",
];

export function canStopImportJob(state: ImportJobState): boolean {
  return !FINAL_STATES.includes(state);
}

/** What the person confirms before stopping. */
export function stopImportJobQuestion(state: ImportJobState): string {
  return state === "processing_data"
    ? "Stop this import now? The batch being written is rolled back; the rows already imported stay."
    : "Stop this import now? Nothing has been imported yet, so nothing is written.";
}

/** "Stopped by Ada, 4 000 rows imported": who stopped a stopped job and what it had written. */
export function stoppedJobText(
  stoppedBy: string | null | undefined,
  importedRows: number | null | undefined
): string {
  const rows = (importedRows ?? 0).toLocaleString("nb-NO");
  return `Stopped by ${stoppedBy ?? "a deleted user"}, ${rows} rows imported`;
}
