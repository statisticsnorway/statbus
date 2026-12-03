import type { ImportDownloadFilter } from "@/lib/import-download-query";

/** The counts of a job's rows that decide which downloads it offers. */
export interface ImportJobDownloadCounts {
  totalRows: number;
  errorCount: number;
  identifierClashCount: number;
  warningCount: number;
  heldBackCount: number;
}

/** A job's download counts, from its row (public.import_job and its identifier_clash_count). */
export function importJobDownloadCounts(job: {
  total_rows?: number | null;
  error_count?: number | null;
  identifier_clash_count?: number | null;
  warning_count?: number | null;
  held_back_warning_row_count?: number | null;
}): ImportJobDownloadCounts {
  return {
    totalRows: job.total_rows ?? 0,
    errorCount: job.error_count ?? 0,
    identifierClashCount: job.identifier_clash_count ?? 0,
    warningCount: job.warning_count ?? 0,
    heldBackCount: job.held_back_warning_row_count ?? 0,
  };
}

export interface ImportJobDownloadSection {
  filter: ImportDownloadFilter;
  label: string;
  rows: number;
}

/**
 * A job's downloads, in the order its Download menu and the command palette list them (6xfw8b): the
 * failed rows apart from the identifier clashes (fixed in their file and uploaded again), the
 * identifier clashes (settled by an identifier correction job), warnings, held back, OK rows and all
 * rows. Only those with rows are offered.
 */
export function importJobDownloadSections(counts: ImportJobDownloadCounts): ImportJobDownloadSection[] {
  const sections: ImportJobDownloadSection[] = [
    {
      filter: "error",
      label: "Errors without identifier clashes",
      rows: counts.errorCount - counts.identifierClashCount,
    },
    { filter: "identifier_clashes", label: "Identifier clashes", rows: counts.identifierClashCount },
    { filter: "warning", label: "Warnings", rows: counts.warningCount },
    { filter: "held_back", label: "Held back", rows: counts.heldBackCount },
    { filter: "ok", label: "OK rows", rows: counts.totalRows - counts.errorCount - counts.warningCount },
    { filter: "full", label: "All rows", rows: counts.totalRows },
  ];
  return sections.filter((section) => section.rows > 0);
}
