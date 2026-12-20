import type { Tables } from "@/lib/database.types";

/**
 * Analyse again (public.import_job_analyse_again, tvnn99): all rows of a job are analysed again, in
 * place, after the system was fixed (a code, an exemption, the definition). Nothing of the earlier
 * analysis stays; to compare two runs, clone the job with its upload instead.
 */

/** The palette label of the action, also its cmdk value, so a suggestion can highlight it. */
export const ANALYSE_AGAIN_LABEL = "Analyse again";

/**
 * Whether the palette offers Analyse again for this job. It mirrors the database's rule in
 * public.import_job_analyse_again, which refuses anything else: a job waiting for review, or one
 * whose analysis failed (failed before processing began and before any approval).
 */
export function canAnalyseImportJobAgain(
  job: Pick<Tables<"import_job">, "state" | "processing_start_at" | "changes_approved_at">,
): boolean {
  return (
    job.state === "waiting_for_review" ||
    (job.state === "failed" && job.processing_start_at === null && job.changes_approved_at === null)
  );
}

/**
 * The event that opens the command palette; its detail may name the item to highlight, so Enter
 * takes it (CommandPalette).
 */
export const TOGGLE_COMMAND_PALETTE_EVENT = "toggle-command-palette";
export interface TogglePaletteDetail {
  suggest?: string;
}

/**
 * Suggests analysing the job shown again: opens the command palette with Analyse again highlighted.
 * Called once the system was fixed for the job on screen, for example when an exemption was made from
 * a refused import cell (07z9tt). The palette offers the action only on the job's data page, and only
 * when canAnalyseImportJobAgain holds; otherwise it opens on its first item.
 */
export function suggestAnalyseAgain(): void {
  document.dispatchEvent(
    new CustomEvent<TogglePaletteDetail>(TOGGLE_COMMAND_PALETTE_EVENT, {
      detail: { suggest: ANALYSE_AGAIN_LABEL },
    }),
  );
}
