import { buildImportDownloadQuery } from "./import-download-query";

const sourceColumns = [
  { dataCol: "stat_ident_raw", sourceCol: "stat_ident" },
  { dataCol: "tax_ident_raw", sourceCol: "tax_ident" },
  { dataCol: "name_raw", sourceCol: "name" },
];

describe("buildImportDownloadQuery", () => {
  it("gives the identifier mismatch file its own columns only, one line per failed row", () => {
    const query = buildImportDownloadQuery({
      filter: "identifier_mismatch",
      jobId: 7,
      dataTable: "import_7_data",
      sourceColumns,
      mismatchColumns: ["failed_row", "unit_type", "name", "stat_ident", "tax_ident_existing", "tax_ident_upload", "tax_ident", "notes"],
    });
    expect(query).toEqual({
      selectBody:
        `SELECT f.line->>'failed_row' AS "failed_row", f.line->>'unit_type' AS "unit_type", f.line->>'name' AS "name", ` +
        `f.line->>'stat_ident' AS "stat_ident", f.line->>'tax_ident_existing' AS "tax_ident_existing", ` +
        `f.line->>'tax_ident_upload' AS "tax_ident_upload", f.line->>'tax_ident' AS "tax_ident", f.line->>'notes' AS "notes" ` +
        `FROM public.import_job_identifier_mismatch_file(7) AS f ORDER BY f.line_no`,
      countSql: "SELECT COUNT(*)::int AS total FROM public.import_job_identifier_mismatch_file(7) AS f",
      prefixColumnCount: 0,
      referenceColumnNames: [],
      filenameSuffix: "-identifier-mismatch",
    });
  });

  it("gives the Identifier conflict file those failed rows, as uploaded, with their errors", () => {
    const query = buildImportDownloadQuery({ filter: "identifier_conflict", jobId: 7, dataTable: "import_7_data", sourceColumns });
    expect(query.selectBody).toBe(
      `SELECT row_id, import.issues_text(errors, (SELECT j FROM public.import_job AS j WHERE j.id = 7)) AS "errors", ` +
        `import.issues_text(warnings, (SELECT j FROM public.import_job AS j WHERE j.id = 7)) AS "warnings", ` +
        `"stat_ident_raw" AS "stat_ident", "tax_ident_raw" AS "tax_ident", "name_raw" AS "name" ` +
        `FROM "import_7_data" WHERE state = 'error' AND row_id IN ` +
        `(SELECT c.row_id FROM public.import_job_identifier_conflicts(7) AS c) ORDER BY row_id`
    );
    expect(query.prefixColumnCount).toBe(3);
    expect(query.filenameSuffix).toBe("-identifier-conflict");
  });

  it("gives the Other errors file the failed rows that are neither an identifier mismatch nor a conflict", () => {
    const query = buildImportDownloadQuery({ filter: "error", jobId: 7, dataTable: "import_7_data", sourceColumns });
    expect(query).toEqual({
      selectBody:
        `SELECT row_id, import.issues_text(errors, (SELECT j FROM public.import_job AS j WHERE j.id = 7)) AS "errors", ` +
        `import.issues_text(warnings, (SELECT j FROM public.import_job AS j WHERE j.id = 7)) AS "warnings", ` +
        `"stat_ident_raw" AS "stat_ident", "tax_ident_raw" AS "tax_ident", "name_raw" AS "name" ` +
        `FROM "import_7_data" WHERE state = 'error' AND row_id NOT IN ` +
        `(SELECT m.row_id FROM public.import_job_identifier_mismatches(7) AS m) AND row_id NOT IN ` +
        `(SELECT c.row_id FROM public.import_job_identifier_conflicts(7) AS c) ORDER BY row_id`,
      countSql:
        `SELECT COUNT(*)::int AS total FROM "import_7_data" WHERE state = 'error' AND row_id NOT IN ` +
        `(SELECT m.row_id FROM public.import_job_identifier_mismatches(7) AS m) AND row_id NOT IN ` +
        `(SELECT c.row_id FROM public.import_job_identifier_conflicts(7) AS c)`,
      prefixColumnCount: 3,
      referenceColumnNames: ["stat_ident", "tax_ident", "name"],
      filenameSuffix: "-other-errors",
    });
  });

  it("gives the full file every row", () => {
    const query = buildImportDownloadQuery({ filter: "full", jobId: 7, dataTable: "import_7_data", sourceColumns });
    expect(query.selectBody).toBe(
      `SELECT row_id, "stat_ident_raw" AS "stat_ident", "tax_ident_raw" AS "tax_ident", "name_raw" AS "name" FROM "import_7_data" ORDER BY row_id`
    );
    expect(query.filenameSuffix).toBe("-full");
  });
});
