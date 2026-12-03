/**
 * Cancelling an import job (hzxry8, gvbvh2). public.import_job_stop ends the worker's running
 * step for the job at once (its current batch rolls back), removes its queued steps and marks it
 * cancelled with who cancelled it. Cancelling is final: there is no resume. Rows of batches already
 * committed stay; the person runs the import again by cloning the job, and undoes written rows by
 * reset or a new import. A job can be cancelled until it ends: finished, failed or cancelled.
 *
 * The stored state value is 'stopped' (public.import_job_state) and the RPC keeps its name
 * import_job_stop; both mean cancelled, as their COMMENT ON says.
 */
import type { Enums } from "@/lib/database.types";

type ImportJobState = Enums<"import_job_state">;

/** The final states: a job in one of them has nothing left to cancel. */
const FINAL_STATES: readonly ImportJobState[] = [
  "finished",
  "failed",
  "stopped",
];

export function canCancelImportJob(state: ImportJobState): boolean {
  return !FINAL_STATES.includes(state);
}

/** What the person confirms before cancelling. */
export function cancelImportJobQuestion(state: ImportJobState): string {
  return state === "processing_data"
    ? "Cancel this import now? The batch being written is rolled back; the rows already imported stay. Cancelling is final: to run it again, clone the job."
    : "Cancel this import now? Nothing has been imported yet, so nothing is written. Cancelling is final: to run it again, clone the job.";
}

/** "Cancelled by Ada, 4 000 rows imported": who cancelled a cancelled job and what it had written. */
export function cancelledJobText(
  cancelledBy: string | null | undefined,
  importedRows: number | null | undefined
): string {
  const rows = (importedRows ?? 0).toLocaleString("nb-NO");
  return `Cancelled by ${cancelledBy ?? "a deleted user"}, ${rows} rows imported`;
}
