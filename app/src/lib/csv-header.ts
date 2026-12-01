import Papa from "papaparse";

/**
 * The column names of a CSV file's header line, read as CSV: a name may be quoted ("tax_ident"),
 * as R's write.csv and many exports write every header, and a quoted name may hold a comma or a
 * doubled quote. The upload names these columns to COPY and states them as the job's file
 * columns (public.import_job_accept_upload_columns), so both see the names the file means, not
 * its quoting.
 */
export function csvHeaderNames(headerLine: string): string[] {
  const parsed = Papa.parse<string[]>(headerLine.replace(/^\uFEFF/, ""), { header: false });
  const first = parsed.data[0] ?? [];
  return first.map((name) => name.trim()).filter((name) => name.length > 0);
}

/** A column name as a PostgreSQL quoted identifier, for COPY's column list. */
export function quotedIdentifier(name: string): string {
  return `"${name.replace(/"/g, '""')}"`;
}
