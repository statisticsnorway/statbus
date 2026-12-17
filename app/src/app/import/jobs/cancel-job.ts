/**
 * Cancelling an import job (hzxry8, gvbvh2). public.import_job_stop ends the worker's running
 * step for the job at once (its current batch rolls back), removes its queued steps and marks it
 * cancelled with who cancelled it. Cancelling is final: there is no resume. Rows of batches already
 * committed stay; the person runs the import again by cloning the job, and undoes written rows by
 * reset or a new import. A job can be cancelled while it runs and nobody decides its fate (nzp2qd):
 * not once it ends (finished, failed or cancelled), and not while it waits for review or has just
 * been approved or rejected, where Reject is the way to end it.
 *
 * The stored state value is 'stopped' (public.import_job_state) and the RPC keeps its name
 * import_job_stop; both mean cancelled, as their COMMENT ON says.
 */
import type { Enums } from "@/lib/database.types";

type ImportJobState = Enums<"import_job_state">;

/** The states with no Cancel: the final ones, which have nothing left to cancel, and the review
 * ones, where a person decides the job's fate with Reject or Approve. */
const NO_CANCEL_STATES: readonly ImportJobState[] = [
  "finished",
  "failed",
  "stopped",
  "waiting_for_review",
  "approved",
  "rejected",
];

export function canCancelImportJob(state: ImportJobState): boolean {
  return !NO_CANCEL_STATES.includes(state);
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

/** "Rejected by Ada, 17.12.2026, 23:44": who rejected a job under review and when (nzp2qd). */
export function rejectedJobText(
  rejectedBy: string | null | undefined,
  rejectedAt: string
): string {
  const when = new Date(rejectedAt).toLocaleString("nb-NO", {
    dateStyle: "short",
    timeStyle: "short",
  });
  return `Rejected by ${rejectedBy ?? "a deleted user"}, ${when}`;
}
