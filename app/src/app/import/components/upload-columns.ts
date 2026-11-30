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
