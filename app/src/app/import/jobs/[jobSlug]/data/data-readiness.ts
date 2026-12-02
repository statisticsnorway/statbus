import type { Enums } from "@/lib/database.types";

/**
 * What the job's data page shows before the job's data table holds the rows it will show.
 *
 * A job reads its uploaded rows into its data table (preparing_data) only when the worker reaches it,
 * which may be after other jobs; until then the data table is empty, or so new that the REST API has
 * not yet loaded it. The page shows this message with a spinner instead of an empty table or an
 * error. It returns null once the data table holds the job's rows (analysing_data and every state
 * after), and for a job waiting for its file, whose page is the upload page.
 */
export function dataNotReadyMessage(state: Enums<"import_job_state"> | null | undefined): string | null {
  switch (state) {
    case "upload_completed":
      return "Uploaded. Waiting for the import worker, which may be finishing other jobs first.";
    case "preparing_data":
      return "Reading the uploaded rows into the job.";
    default:
      return null;
  }
}

/**
 * A REST error that means the job's data table exists in the database but the REST API has not
 * loaded it yet (PostgREST PGRST205: the table is not in its schema cache). It does so within moments
 * of the job's tables being made (admin.import_job_generate notifies it), so the page waits and asks
 * again rather than showing an error.
 */
export function isTableNotLoadedYet(error: unknown): boolean {
  return typeof error === "object" && error !== null && (error as { code?: unknown }).code === "PGRST205";
}
