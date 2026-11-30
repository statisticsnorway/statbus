// dbmsxy: the upload names the file's columns before anything is sent; the job's source columns
// decide which are imported and which are ignored.
import {
  columnStatuses,
  importedColumnNames,
  jobMode,
  jobSourceColumns,
  refusedColumns,
  refusedColumnsMessage,
  unreadValidityColumns,
  uploadColumns,
} from "./upload-columns";

const snapshot = {
  import_source_column_list: [
    { column_name: "tax_ident" },
    { column_name: "name" },
    { column_name: "latitude" },
    { column_name: "longitude" },
  ],
};

describe("upload columns", () => {
  it("reads the job's source columns from its definition snapshot", () => {
    expect(jobSourceColumns(snapshot)).toEqual([
      "tax_ident",
      "name",
      "latitude",
      "longitude",
    ]);
    expect(jobSourceColumns(null)).toEqual([]);
  });

  it("a coordinates file imports its known columns and names the unknown one as ignored", () => {
    const columns = uploadColumns(
      ["tax_ident", "latitude", "longitude", "comment"],
      jobSourceColumns(snapshot)
    );
    expect(columns).toEqual([
      { name: "tax_ident", imported: true },
      { name: "latitude", imported: true },
      { name: "longitude", imported: true },
      { name: "comment", imported: false },
    ]);
    expect(importedColumnNames(columns)).toEqual([
      "tax_ident",
      "latitude",
      "longitude",
    ]);
  });

  it("names are compared as sent: trimmed, case-sensitive, blank header cells dropped", () => {
    const columns = uploadColumns(
      [" tax_ident ", "Name", ""],
      jobSourceColumns(snapshot)
    );
    expect(columns).toEqual([
      { name: "tax_ident", imported: true },
      { name: "Name", imported: false },
    ]);
  });
});

// dbmsxy (owner 2026-11-30 06:33): a column the definition ignores on purpose is told apart from one
// it does not know; only the unknown ones need the person's confirmation before Upload.
describe("column status", () => {
  const withIgnored = {
    import_source_column_list: [
      { id: 1, column_name: "tax_ident" },
      { id: 2, column_name: "name" },
      { id: 3, column_name: "hjemmeside" },
    ],
    // The snapshot lists the mappings to a data column; an ignored source column has none
    // (admin.import_job_derive), as in a BRREG definition.
    import_mapping_list: [{ source_column: { id: 1 } }, { source_column: { id: 2 } }],
  };

  it("marks each column imported, ignored by the definition, or unknown", () => {
    expect(
      columnStatuses(["tax_ident", "hjemmeside", "my_notes", "name"], withIgnored).map((c) => [c.name, c.status])
    ).toEqual([
      ["tax_ident", "imported"],
      ["hjemmeside", "ignored_by_definition"],
      ["my_notes", "unknown"],
      ["name", "imported"],
    ]);
  });

  it("names the file's validity columns the job does not read, so their dates are not used", () => {
    const statuses = columnStatuses(["tax_ident", "valid_from", "valid_to", "my_notes"], withIgnored);
    expect(unreadValidityColumns(statuses)).toEqual(["valid_from", "valid_to"]);
  });
});

describe("refused columns (2tsdqp)", () => {
  const formal = { import_definition: { mode: "establishment_formal" } };
  const informal = { import_definition: { mode: "establishment_informal" } };

  it("an establishment-of-legal-unit file with sector and legal form refuses both, naming them", () => {
    const header = [
      "tax_ident",
      "legal_unit_tax_ident",
      "sector_code",
      "name",
      "legal_form_code",
    ];
    const refused = refusedColumns(header, jobMode(formal));
    expect(refused).toEqual(["sector_code", "legal_form_code"]);
    expect(refusedColumnsMessage(refused)).toBe(
      "This file has the columns sector_code, legal_form_code. An establishment of a legal unit takes " +
        "them from its legal unit. Remove the columns from the file, or upload them with the legal units."
    );
  });

  it("an establishment directly under an enterprise keeps its sector", () => {
    expect(
      refusedColumns(["tax_ident", "sector_code"], jobMode(informal))
    ).toEqual([]);
  });

  it("a legal unit file is never refused for these columns", () => {
    const legalUnit = { import_definition: { mode: "legal_unit" } };
    expect(
      refusedColumns(
        ["tax_ident", "sector_code", "legal_form_code"],
        jobMode(legalUnit)
      )
    ).toEqual([]);
  });

  it("one refused column is named in the singular", () => {
    expect(refusedColumnsMessage(["sector_code"])).toBe(
      "This file has the column sector_code. An establishment of a legal unit takes it from its " +
        "legal unit. Remove the column from the file, or upload it with the legal units."
    );
  });
});
