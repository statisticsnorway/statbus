import type { ImportDownloadFilter } from "@/lib/import-download-query";

/** The counts of a job's rows that decide which downloads it offers. */
export interface ImportJobDownloadCounts {
  totalRows: number;
  errorCount: number;
  identifierMismatchCount: number;
  identifierConflictCount: number;
  warningCount: number;
  heldBackCount: number;
}

/** A job's download counts, from its row (public.import_job, its identifier_mismatch_count and identifier_conflict_count). */
export function importJobDownloadCounts(job: {
  total_rows?: number | null;
  error_count?: number | null;
  identifier_mismatch_count?: number | null;
  identifier_conflict_count?: number | null;
  warning_count?: number | null;
  held_back_warning_row_count?: number | null;
}): ImportJobDownloadCounts {
  return {
    totalRows: job.total_rows ?? 0,
    errorCount: job.error_count ?? 0,
    identifierMismatchCount: job.identifier_mismatch_count ?? 0,
    identifierConflictCount: job.identifier_conflict_count ?? 0,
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
 * A job's downloads, in the order its Download menu and the command palette list them (6xfw8b). The
 * failed rows go by the kind their error message leads with, under the same name: Identifier mismatch
 * (the file an identifier correction job settles), Identifier conflict and Other errors (fixed in their
 * file and uploaded again). Then warnings, held back, OK rows and all rows. Only those with rows are offered.
 */
export function importJobDownloadSections(counts: ImportJobDownloadCounts): ImportJobDownloadSection[] {
  const sections: ImportJobDownloadSection[] = [
    { filter: "identifier_mismatch", label: "Identifier mismatch", rows: counts.identifierMismatchCount },
    { filter: "identifier_conflict", label: "Identifier conflict", rows: counts.identifierConflictCount },
    {
      filter: "error",
      label: "Other errors",
      rows: counts.errorCount - counts.identifierMismatchCount - counts.identifierConflictCount,
    },
    { filter: "warning", label: "Warnings", rows: counts.warningCount },
    { filter: "held_back", label: "Held back", rows: counts.heldBackCount },
    { filter: "ok", label: "OK rows", rows: counts.totalRows - counts.errorCount - counts.warningCount },
    { filter: "full", label: "All rows", rows: counts.totalRows },
  ];
  return sections.filter((section) => section.rows > 0);
}
