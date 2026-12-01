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

/** A column the definition does not know, with the known cause when there is one. */
export interface UnknownColumn {
  name: string;
  reason: string | null;
}

/** Columns the job fills itself for one reason, e.g. its dates from its time frame. */
export interface FilledByJobGroup {
  reason: string;
  names: string[];
}

/** What the upload page shows about the file's columns. */
export interface UploadColumnsView {
  used: string[];
  ignored: string[];
  unknown: UnknownColumn[];
  filledByJob: FilledByJobGroup[];
}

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
  const filledByJob: FilledByJobGroup[] = [];
  for (const r of shown.filter((r) => r.use === "filled_by_job")) {
    const reason = r.reason ?? "The job fills these values itself";
    const group = filledByJob.find((g) => g.reason === reason);
    if (group) group.names.push(r.column_name);
    else filledByJob.push({ reason, names: [r.column_name] });
  }
  return {
    used: shown.filter((r) => r.use === "used").map((r) => r.column_name),
    ignored: shown.filter((r) => r.use === "ignored").map((r) => r.column_name),
    unknown: shown
      .filter((r) => r.use === "unknown")
      .map((r) => ({ name: r.column_name, reason: r.reason })),
    filledByJob,
  };
}

/** "a", "a and b", "a, b and c". */
function listNames(names: string[]): string {
  return names.length <= 1
    ? names.join("")
    : `${names.slice(0, -1).join(", ")} and ${names[names.length - 1]}`;
}

/** The line for columns the job fills itself, phrased from the database's reason. */
export function filledByJobMessage(group: FilledByJobGroup): string {
  const verb = group.names.length === 1 ? "is" : "are";
  return `${group.reason}, so the file's ${listNames(group.names)} ${verb} not used.`;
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
