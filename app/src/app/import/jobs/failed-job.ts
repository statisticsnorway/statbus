import type { Enums } from "@/lib/database.types";

const formatNumber = (num: number | null | undefined): string => (num ?? 0).toLocaleString("nb-NO");

/** The fields of a job its Processed cell reads. */
export interface ProcessedJob {
  state: Enums<"import_job_state">;
  total_rows: number | null;
  imported_rows: number | null;
  error_count: number | null;
  import_completed_pct: number | null;
}

/**
 * The jobs list's Processed text: the rows a job can import (those without an error), and while
 * it processes, how many of them are in. A failed job counts the rows it did import: 0 when it
 * failed before processing, the earlier batches' rows when processing failed (tvmtk4).
 */
export function processedText(job: ProcessedJob): string {
  if (job.state === "failed") return formatNumber(job.imported_rows);
  const processableRows = (job.total_rows ?? 0) - (job.error_count ?? 0);
  const isProcessingComplete = job.state === "finished" || job.import_completed_pct === 100;
  return isProcessingComplete
    ? formatNumber(processableRows)
    : `${formatNumber(job.imported_rows)}/${formatNumber(processableRows)}`;
}

/**
 * What the data page calls the rows without errors or warnings: ok, but in a failed job they were
 * not imported either, since a failed job imports nothing (tvmtk4).
 */
export function okRowsLabel(state: Enums<"import_job_state"> | null | undefined): string {
  return state === "failed" ? "not imported" : "ok";
}

/** The fields of a job its row-count chip reads. */
export interface RowCountJob {
  state: Enums<"import_job_state">;
  total_rows: number | null;
  error_count: number | null;
  warning_count: number | null;
}

/**
 * The jobs list's row-count chip: rows ok, warned and in error. A failed job imports nothing, so
 * none of its rows is ok: those without an error or warning count as not imported (tvmtk4).
 */
export function rowCounts(job: RowCountJob): { ok: number; notImported: number; warn: number; err: number } {
  const err = job.error_count ?? 0;
  const warn = job.warning_count ?? 0;
  const clean = Math.max(0, (job.total_rows ?? 0) - err - warn);
  return job.state === "failed" ? { ok: 0, notImported: clean, warn, err } : { ok: clean, notImported: 0, warn, err };
}

/**
 * The jobs list's Processed bar: shown once a job processes, and for a failed job, whose bar is
 * red and fills with the share of its rows imported before it failed (tvmtk4).
 */
export function processedBar(job: ProcessedJob): { value: number; failed: boolean } | null {
  if (job.state === "failed") {
    const total = job.total_rows ?? 0;
    return { value: total > 0 ? ((job.imported_rows ?? 0) / total) * 100 : 0, failed: true };
  }
  if ((job.state === "processing_data" || job.state === "finished") && job.import_completed_pct != null) {
    return { value: job.import_completed_pct, failed: false };
  }
  return null;
}
