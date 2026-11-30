/**
 * The columns an upload carries (dbmsxy). The file's header is matched against the import job's
 * source columns (definition_snapshot.import_source_column_list) before anything is sent: a
 * column the job knows is imported, one it does not know is ignored and named so. The job records
 * the whole header in its column list (public.import_job_column, through
 * import_job_accept_upload_columns); the import writes only the used columns, so a column absent
 * from the file never changes a stored value.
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
 * What the import does with one column of the file (dbmsxy, owner 2026-11-30 06:33):
 * imported: a column of this import, written;
 * ignored_by_definition: a column the definition names and skips on purpose (import_mapping.is_ignored),
 *   shown as such, no confirmation needed;
 * unknown: a column the definition does not know; the person confirms uploading without it.
 */
export type ColumnStatus = "imported" | "ignored_by_definition" | "unknown";

/** One header column of the file and what the import does with it. */
export interface FileColumn {
  name: string;
  status: ColumnStatus;
}

interface SnapshotSourceColumn {
  id: number;
  column_name: string;
}
interface SnapshotMappingItem {
  source_column?: { id?: number } | null;
}

/**
 * The file's header (trimmed, blank cells dropped), each column with what the import does with it.
 * A source column the definition ignores (import_mapping.is_ignored) is in the snapshot's source
 * columns but has no entry in its mapping list, which holds the mappings to a data column
 * (admin.import_job_derive).
 */
export function columnStatuses(header: string[], definitionSnapshot: unknown): FileColumn[] {
  const snapshot = definitionSnapshot as {
    import_source_column_list?: SnapshotSourceColumn[];
    import_mapping_list?: SnapshotMappingItem[];
  } | null;
  const sources = Array.isArray(snapshot?.import_source_column_list) ? snapshot.import_source_column_list : [];
  const mappings = Array.isArray(snapshot?.import_mapping_list) ? snapshot.import_mapping_list : [];
  const mappedIds = new Set(mappings.map((m) => m.source_column?.id).filter((id) => id != null));
  const byName = new Map(sources.map((s) => [s.column_name, s]));
  return header
    .map((name) => name.trim())
    .filter((name) => name !== "")
    .map((name) => {
      const source = byName.get(name);
      const status: ColumnStatus = !source
        ? "unknown"
        : mappedIds.has(source.id)
          ? "imported"
          : "ignored_by_definition";
      return { name, status };
    });
}

/** The validity columns a file may carry; a job that takes its period elsewhere does not read them. */
const VALIDITY_COLUMNS = ["valid_from", "valid_to", "valid_until"];

/**
 * The file's validity columns this import does not read, in file order: the job takes its period
 * from its time frame, so the file's own dates are not used. A person who put dates in the file meant
 * them, so the upload page says so beside the confirmation.
 */
export function unreadValidityColumns(columns: FileColumn[]): string[] {
  return columns.filter((c) => c.status === "unknown" && VALIDITY_COLUMNS.includes(c.name)).map((c) => c.name);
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
