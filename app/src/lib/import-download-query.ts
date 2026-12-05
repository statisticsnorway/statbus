// The SQL behind a job's downloads (app/api/import/download/route.ts): which rows each download has
// and which columns. Kept apart from the route so the choice of rows and columns is tested on its own.

// A job's failed rows are downloaded by the kind their error message leads with (lib/import-issue-help.ts):
// Identifier mismatch, Identifier conflict, and every other error.
export const IMPORT_DOWNLOAD_FILTERS = [
  "identifier_mismatch",
  "identifier_conflict",
  "error",
  "warning",
  "held_back",
  "ok",
  "full",
] as const;
export type ImportDownloadFilter = (typeof IMPORT_DOWNLOAD_FILTERS)[number];

export function isImportDownloadFilter(value: string | null): value is ImportDownloadFilter {
  return value !== null && (IMPORT_DOWNLOAD_FILTERS as readonly string[]).includes(value);
}

export interface SourceColumnEntry {
  dataCol: string;
  sourceCol: string;
}

export interface ImportDownloadQuery {
  /** SELECT ... ORDER BY, for COPY and the Excel cursor. */
  selectBody: string;
  /** SELECT COUNT(*)::int AS total ..., the rows the download has. */
  countSql: string;
  /** Columns before the file's own columns: row_id, errors, warnings. */
  prefixColumnCount: number;
  /** The file's own columns, as data columns named <column>_raw, for the Excel reference sheets. */
  referenceColumnNames: string[];
  /** File name: <slug><suffix>.csv|xlsx. */
  filenameSuffix: string;
}

export function quoteIdent(name: string): string {
  return `"${name.replace(/"/g, '""')}"`;
}

/** File name suffix per download, e.g. <slug>-identifier-mismatch.csv. */
export const IMPORT_DOWNLOAD_FILENAME_SUFFIX: Record<ImportDownloadFilter, string> = {
  identifier_mismatch: "-identifier-mismatch",
  identifier_conflict: "-identifier-conflict",
  error: "-other-errors",
  warning: "-warnings",
  held_back: "-held-back",
  ok: "-ok-rows",
  full: "-full",
};

// The rows of a job with an Identifier mismatch (public.import_job_identifier_mismatches), settled by an
// identifier correction job, and those with an Identifier conflict (public.import_job_identifier_conflicts):
// each their own download, so Other errors leaves them out.
function mismatchRowIds(jobId: number): string {
  return `SELECT m.row_id FROM public.import_job_identifier_mismatches(${Number(jobId)}) AS m`;
}
function conflictRowIds(jobId: number): string {
  return `SELECT c.row_id FROM public.import_job_identifier_conflicts(${Number(jobId)}) AS c`;
}

export function buildImportDownloadQuery(args: {
  filter: ImportDownloadFilter;
  jobId: number;
  dataTable: string;
  sourceColumns: SourceColumnEntry[];
  /** The mismatch file's header (public.import_job_identifier_mismatch_columns), for identifier_mismatch. */
  mismatchColumns?: string[];
}): ImportDownloadQuery {
  const { filter, jobId, dataTable, sourceColumns } = args;
  const filenameSuffix = IMPORT_DOWNLOAD_FILENAME_SUFFIX[filter];

  if (filter === "identifier_mismatch") {
    // The mismatch file: its columns are those public.import_job_identifier_mismatch_columns names, each
    // read from the line public.import_job_identifier_mismatch_file gives per failed row.
    const columns = args.mismatchColumns ?? [];
    const from = `FROM public.import_job_identifier_mismatch_file(${Number(jobId)}) AS f`;
    const select = columns.length
      ? columns.map((c) => `f.line->>${quoteLiteral(c)} AS ${quoteIdent(c)}`).join(", ")
      : `NULL::text AS "failed_row"`;
    return {
      selectBody: `SELECT ${select} ${from} ORDER BY f.line_no`,
      countSql: `SELECT COUNT(*)::int AS total ${from}`,
      prefixColumnCount: 0,
      referenceColumnNames: [],
      filenameSuffix,
    };
  }

  const sourceSelect = sourceColumns
    .map((e) => `${quoteIdent(e.dataCol)} AS ${quoteIdent(e.sourceCol)}`)
    .join(", ");

  // row_id and errors/warnings are added so users can identify problem rows and see what went wrong:
  // download, correct in Excel or CSV, upload again. The upload strips these columns again
  // (api/import/upload/route.ts and lib/excel-to-csv.ts). The failed rows have errors and warnings.
  // Each error and warning reads as plain text under the file's own column name
  // (import.issues_text, tvmtk4); the database keeps them keyed by data column.
  const jobRow = `(SELECT j FROM public.import_job AS j WHERE j.id = ${Number(jobId)})`;
  const failed = filter === "error" || filter === "identifier_conflict";
  const problemColumns =
    failed
      ? `import.issues_text(errors, ${jobRow}) AS "errors", import.issues_text(warnings, ${jobRow}) AS "warnings"`
      : filter === "warning" || filter === "held_back"
        ? `import.issues_text(warnings, ${jobRow}) AS "warnings"`
        : null;

  const where =
    filter === "error"
      ? `WHERE state = 'error' AND row_id NOT IN (${mismatchRowIds(jobId)}) AND row_id NOT IN (${conflictRowIds(jobId)})`
      : filter === "identifier_conflict"
        ? `WHERE state = 'error' AND row_id IN (${conflictRowIds(jobId)})`
        : filter === "warning"
        ? `WHERE warnings IS NOT NULL AND warnings != '{}'::jsonb`
        : // Rows held back by a review that approved only the OK rows (public.import_row_action_type hold).
          filter === "held_back"
          ? `WHERE action = 'hold'`
          : filter === "ok"
            ? `WHERE state != 'error' AND (errors IS NULL OR errors = '{}'::jsonb) AND (warnings IS NULL OR warnings = '{}'::jsonb)`
            : "";

  const from = `FROM ${quoteIdent(dataTable)} ${where}`.trim();
  const selectColumns = problemColumns ? `row_id, ${problemColumns}, ${sourceSelect}` : `row_id, ${sourceSelect}`;
  return {
    selectBody: `SELECT ${selectColumns} ${from} ORDER BY row_id`,
    countSql: `SELECT COUNT(*)::int AS total ${from}`,
    prefixColumnCount: failed ? 3 : filter === "warning" || filter === "held_back" ? 2 : 1,
    referenceColumnNames: sourceColumns.map((e) => e.dataCol.replace(/_raw$/, "")),
    filenameSuffix,
  };
}

function quoteLiteral(value: string): string {
  return `'${value.replace(/'/g, "''")}'`;
}
