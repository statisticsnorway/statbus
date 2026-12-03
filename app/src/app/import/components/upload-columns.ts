/**
 * The columns an upload carries (dbmsxy). The database answers what the job does with each column
 * of the file's header (public.import_job_preview_columns, without saving); these helpers turn that
 * answer into what the upload page shows. The upload states the header on the job
 * (public.import_job_accept_upload_columns), which records the same answer in public.import_job_column.
 */
import type { Enums } from "@/lib/database.types";

export type ColumnUse = Enums<"import_job_column_use">;

/** One row of public.import_job_preview_columns: a header column and what the job does with it. */
export interface PreviewColumn {
  ordinal: number;
  column_name: string;
  use: ColumnUse;
  data_column: string | null;
  reason: string | null;
}

/** A column this import does not take, with the known cause when there is one. */
export interface UnknownColumn {
  name: string;
  reason: string | null;
}

/** What the upload page shows about the file's columns. */
export interface UploadColumnsView {
  used: string[];
  ignored: string[];
  /**
   * Columns this import does not take, in file order, each confirmed in one warning (owner
   * 2026-12-01 17:21): columns the definition does not know, and the file's own dates when the
   * import takes its dates from its time frame (FILE_DATE_COLUMNS, also listed in fileDates).
   */
  unknown: UnknownColumn[];
  /** The file's date columns this import does not read, explained in their own section. */
  fileDates: string[];
}

/**
 * The columns of a file that give its rows' dates (the valid time step's source columns, and
 * valid_until, which some files carry for valid_to). Named here, by the owner's decision of
 * 2026-12-01 17:21, so the warning can say why the import does not read them and what to do.
 */
export const FILE_DATE_COLUMNS = ["valid_from", "valid_to", "valid_until"];

/** The file's header as the upload sends it: trimmed, blank header cells dropped. */
export function headerNames(header: string[]): string[] {
  return header.map((name) => name.trim()).filter((name) => name !== "");
}

/** The database's answer, in file order, turned into the view; `hidden` columns are named elsewhere. */
export function uploadColumnsView(
  rows: PreviewColumn[],
  hidden: string[] = []
): UploadColumnsView {
  const shown = [...rows]
    .sort((a, b) => a.ordinal - b.ordinal)
    .filter((r) => !hidden.includes(r.column_name));
  const notTaken = shown.filter(
    (r) => r.use === "unknown" || r.use === "filled_by_job"
  );
  return {
    used: shown.filter((r) => r.use === "used").map((r) => r.column_name),
    ignored: shown.filter((r) => r.use === "ignored").map((r) => r.column_name),
    unknown: notTaken.map((r) => ({
      name: r.column_name,
      // A date column's reason is its own section (fileDates); the list only names it.
      reason: FILE_DATE_COLUMNS.includes(r.column_name) ? null : r.reason,
    })),
    fileDates: notTaken
      .map((r) => r.column_name)
      .filter((name) => FILE_DATE_COLUMNS.includes(name)),
  };
}

/** "a", "a and b", "a, b and c". */
function listNames(names: string[]): string {
  return names.length <= 1
    ? names.join("")
    : `${names.slice(0, -1).join(", ")} and ${names[names.length - 1]}`;
}

/** The job's time frame or dates, as the import page's header names them (summarizeJob). */
export interface JobPeriod {
  /** The frame's name, e.g. "Live frame (2026)"; null for dates set on the job without a frame. */
  frame: string | null;
  /** The period, e.g. "2026-01-01 – Present". */
  period: string;
}

/** Where this import places its data: in its time frame, or between the job's own dates. */
export function jobPeriodLine(job: JobPeriod): string {
  return job.frame
    ? `The data in this import is placed in the ${job.frame}, ${job.period}.`
    : `The data in this import is valid ${job.period}.`;
}

/**
 * Why the file's dates are not read, and how to use them: a definition of the same kind that takes
 * its dates from the file's columns, when there is one.
 */
export function fileDatesMessage(
  fileDates: string[],
  job: JobPeriod,
  sourceDatesDefinition: string | null
): string {
  const these = listNames(fileDates);
  const verb = fileDates.length === 1 ? "is" : "are";
  const placed = job.frame ? `placed in the ${job.frame}` : `valid ${job.period}`;
  const use = sourceDatesDefinition
    ? ` To use the file's own dates, choose the import "${sourceDatesDefinition}".`
    : "";
  return `The file's dates: ${these} ${verb} not used, because the data in this import is ${placed}.${use}`;
}

/** What an empty value in the file does, for Simple. */
export function emptyValuesLine(emptyCells: "patch" | "upsert", correctsIdentifiers = false): string {
  if (correctsIdentifiers) {
    return emptyCells === "upsert"
      ? "An empty new value removes the identifier."
      : "An empty new value is an error: write the corrected value.";
  }
  return emptyCells === "upsert"
    ? "Empty values clear the stored value."
    : "Empty values change nothing.";
}

/** Which units the file may touch (import_job.strategy), for Simple. */
export function unitsLine(strategy: string): string {
  return strategy === "update_only"
    ? "Changes only units that exist."
    : "Creates units the register lacks and updates the others.";
}

/** A column of the preview table: its place in the file's rows, and whether the import takes it. */
export interface PreviewTableColumn {
  index: number;
  name: string;
  /** Not taken by this import: shown in amber, the same columns as the warning names. */
  notTaken: boolean;
}

/**
 * The preview table's columns (owner 2026-12-01 21:42): a column the import does not take is shown
 * in amber, as the warning names it; once the person ticks "Upload without them", those columns
 * leave the preview, so it shows what the import will read.
 */
export function previewTableColumns(
  columnNames: string[],
  notTaken: string[],
  confirmed: boolean
): PreviewTableColumn[] {
  return columnNames
    .map((name, index) => ({ index, name, notTaken: notTaken.includes(name.trim()) }))
    .filter((column) => !(confirmed && column.notTaken));
}

/** The amber warning's text for columns the definition does not know. */
export function unknownColumnsMessage(unknown: UnknownColumn[]): string {
  const count =
    unknown.length === 1
      ? "1 column is not part of this import"
      : `${unknown.length} columns are not part of this import`;
  const named = unknown
    .map((c) => (c.reason ? `${c.name} (${c.reason})` : c.name))
    .join(", ");
  return `${count}: ${named}. ${unknown.length === 1 ? "Its values" : "Their values"} will not be imported.`;
}

/**
 * Columns that belong to the legal unit, not to an establishment of it (2tsdqp): an
 * establishment_formal row takes its sector from its legal unit (the establishment table allows
 * sector_id only with enterprise_id), and legal form is a legal unit's column only. An
 * establishment directly under an enterprise (establishment_informal) keeps its own sector.
 */
const LEGAL_UNIT_COLUMNS = ["sector_code", "legal_form_code"];

/** The job's import mode, from its definition snapshot. */
export function jobMode(definitionSnapshot: unknown): string | null {
  const mode = (
    definitionSnapshot as { import_definition?: { mode?: unknown } } | null
  )?.import_definition?.mode;
  return typeof mode === "string" ? mode : null;
}

/**
 * The file's columns an establishment of a legal unit cannot hold, in file order. The upload is
 * refused while there are any, naming them (refusedColumnsMessage).
 */
export function refusedColumns(
  header: string[],
  mode: string | null
): string[] {
  if (mode !== "establishment_formal") return [];
  return headerNames(header).filter((name) => LEGAL_UNIT_COLUMNS.includes(name));
}

/** Why the upload is refused, naming the columns and what to do. */
export function refusedColumnsMessage(columns: string[]): string {
  const these = columns.length === 1 ? "column" : "columns";
  return (
    `This file has the ${these} ${columns.join(", ")}. An establishment of a legal unit takes ` +
    `${columns.length === 1 ? "it" : "them"} from its legal unit. Remove the ${these} from the file, ` +
    `or upload ${columns.length === 1 ? "it" : "them"} with the legal units.`
  );
}
