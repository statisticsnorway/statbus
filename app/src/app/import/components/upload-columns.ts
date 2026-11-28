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

/** How the file's imported columns answer an empty cell when the job clears per column. */
export interface EmptyCellColumns {
  /** Imported columns whose empty cell may clear the stored value (public.clearable_columns). */
  clearable: string[];
  /** Imported columns that always keep their stored value (name, status, identifiers, links, ...). */
  alwaysKept: string[];
}

/** The imported columns split into those a per-column choice may clear and those always kept. */
export function emptyCellColumns(imported: string[], clearable: string[]): EmptyCellColumns {
  const canClear = new Set(clearable);
  return {
    clearable: imported.filter((name) => canClear.has(name)),
    alwaysKept: imported.filter((name) => !canClear.has(name)),
  };
}

/**
 * Ticks or unticks a column for clearing, with the columns of the file cleared together with it
 * (the coordinates), so a choice the database refuses cannot be made.
 */
export function toggleClearColumn(
  ticked: string[],
  column: string,
  on: boolean,
  inFile: string[]
): string[] {
  const together = CLEARED_TOGETHER.find((group) => group.includes(column)) ?? [column];
  const affected = together.filter((name) => name === column || inFile.includes(name));
  const rest = ticked.filter((name) => !affected.includes(name));
  return on ? [...rest, ...affected] : rest;
}
