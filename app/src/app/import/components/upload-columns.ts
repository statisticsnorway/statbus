/**
 * The columns an upload carries (dbmsxy). The file's header is matched against the import job's
 * source columns (definition_snapshot.import_source_column_list) before anything is sent: a
 * column the job knows is imported, one it does not know is ignored and named so. The job records
 * the whole header as upload_columns (the upload route checks the file against it); the import
 * writes only the imported columns, so a column absent from the file never changes a stored value.
 */

/** One header column of the chosen file, and whether this import takes it. */
export interface UploadColumn {
  name: string;
  imported: boolean;
}

/** A job's source column as its definition snapshot lists it. */
interface SourceColumn {
  column_name: string;
}

/** The source column names of a job, from its definition snapshot. */
export function jobSourceColumns(definitionSnapshot: unknown): string[] {
  const list = (
    definitionSnapshot as { import_source_column_list?: SourceColumn[] } | null
  )?.import_source_column_list;
  return Array.isArray(list) ? list.map((c) => c.column_name) : [];
}

/**
 * The file's header, each column marked imported or ignored. Header names are compared as the
 * upload route sends them: trimmed, case-sensitive.
 */
export function uploadColumns(
  header: string[],
  sourceColumns: string[]
): UploadColumn[] {
  const known = new Set(sourceColumns);
  return header
    .map((name) => name.trim())
    .filter((name) => name !== "")
    .map((name) => ({ name, imported: known.has(name) }));
}

/** The imported columns, in file order: those the import writes, and those a blank cell may clear. */
export function importedColumnNames(columns: UploadColumn[]): string[] {
  return columns.filter((c) => c.imported).map((c) => c.name);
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
  return header
    .map((name) => name.trim())
    .filter((name) => LEGAL_UNIT_COLUMNS.includes(name));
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

/**
 * Columns cleared together (import.clearable_raw_columns): a location has both latitude and
 * longitude or neither, and altitude only with them.
 */
const CLEARED_TOGETHER: string[][] = [["latitude", "longitude", "altitude"]];

/** The columns that give a row's validity period (the source-dates definitions take them). */
const VALIDITY_COLUMNS = ["valid_from", "valid_to", "valid_until"];

/**
 * Validity columns the file has but this import does not know, in file order: the job takes its
 * period from its time frame or dates, so the file's own dates are not used. Worth a warning,
 * since a person who put dates in the file meant them (a source-dates definition would read them).
 */
export function ignoredValidityColumns(columns: UploadColumn[]): string[] {
  return columns
    .filter((c) => !c.imported && VALIDITY_COLUMNS.includes(c.name))
    .map((c) => c.name);
}

/**
 * What the import does with one column of the file (owner 2026-11-29), shown under its name:
 * use: a filled cell sets the value, an empty cell keeps the stored value;
 * use_clears: a filled cell sets the value, an empty cell clears the stored value;
 * ignore: the column is not imported, as if the file did not have it.
 */
export type ColumnUse = "use" | "use_clears" | "ignore";

/** The person's choice per column; a column not in it uses the default for its kind (columnUse). */
export type ColumnChoices = Record<string, ColumnUse>;

/**
 * What the import does with a column. A column the import does not know is ignored: it cannot be
 * used, and Upload waits until the person has set it to ignore (unacknowledgedColumns), so nothing
 * is dropped silently. A known column is used unless the person chose otherwise.
 */
export function columnUse(column: UploadColumn, choices: ColumnChoices): ColumnUse {
  if (!column.imported) return "ignore";
  return choices[column.name] ?? "use";
}

/**
 * The behaviours a person may choose for a known column. A column whose empty cell may clear a
 * stored value is offered use, use_clears and ignore; any other (an identifier, a name, a link) is
 * always used, since the import needs it.
 */
export function columnUseOptions(name: string, clearable: string[]): ColumnUse[] {
  return clearable.includes(name) ? ["use", "use_clears", "ignore"] : ["use"];
}

/** Columns the import does not know that the person has not yet set to ignore, in file order. */
export function unacknowledgedColumns(columns: UploadColumn[], choices: ColumnChoices): string[] {
  return columns.filter((c) => !c.imported && choices[c.name] !== "ignore").map((c) => c.name);
}

/**
 * Sets one column's behaviour, with the file's columns that go with it (the coordinates are used,
 * cleared or ignored together, as the database requires).
 */
export function chooseColumnUse(
  choices: ColumnChoices,
  column: string,
  use: ColumnUse,
  inFile: string[]
): ColumnChoices {
  const together = CLEARED_TOGETHER.find((group) => group.includes(column)) ?? [column];
  const affected = together.filter((name) => name === column || inFile.includes(name));
  return { ...choices, ...Object.fromEntries(affected.map((name) => [name, use])) };
}

/** What the job stores for its columns (import_job): which it ignores, and what an empty cell does. */
export interface ColumnAnswer {
  ignored_columns: string[] | null;
  empty_cells: "keep" | "clear" | "per_column";
  empty_cells_clear_columns: string[] | null;
}

/**
 * The job's answer from the columns' behaviours. Only known columns are stored as ignored (a
 * column the import does not know is never imported). Empty cells: none clearing keeps every
 * stored value, some clearing clear only those (per_column).
 */
export function columnAnswer(columns: UploadColumn[], choices: ColumnChoices): ColumnAnswer {
  const known = columns.filter((c) => c.imported);
  const ignored = known.filter((c) => columnUse(c, choices) === "ignore").map((c) => c.name);
  const clears = known.filter((c) => columnUse(c, choices) === "use_clears").map((c) => c.name);
  return {
    ignored_columns: ignored.length > 0 ? ignored : null,
    empty_cells: clears.length > 0 ? "per_column" : "keep",
    empty_cells_clear_columns: clears.length > 0 ? clears : null,
  };
}

/**
 * The behaviours of a job's stored answer, for the file's known columns (a job made from the
 * command palette or a clone may already answer): clear makes every clearable column clear.
 */
export function choicesFromJob(
  job: { empty_cells: string; empty_cells_clear_columns: string[] | null; ignored_columns: string[] | null },
  columns: UploadColumn[],
  clearable: string[]
): ColumnChoices {
  const choices: ColumnChoices = {};
  for (const c of columns.filter((col) => col.imported)) {
    if (job.ignored_columns?.includes(c.name)) choices[c.name] = "ignore";
    else if (job.empty_cells === "clear" && clearable.includes(c.name)) choices[c.name] = "use_clears";
    else if (job.empty_cells === "per_column" && job.empty_cells_clear_columns?.includes(c.name)) choices[c.name] = "use_clears";
  }
  return choices;
}

/** True when the job's stored answer differs from plain use, so the page opens in Advanced. */
export function choicesAreAdvanced(choices: ColumnChoices): boolean {
  return Object.values(choices).some((use) => use !== "use");
}
