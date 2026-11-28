// dbmsxy: the upload names the file's columns before anything is sent; the job's source columns
// decide which are imported and which are ignored.
import {
  emptyCellColumns,
  importedColumnNames,
  jobMode,
  jobSourceColumns,
  refusedColumns,
  refusedColumnsMessage,
  toggleClearColumn,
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

describe("empty cells per column (dbmsxy)", () => {
  const clearable = ["birth_date", "latitude", "longitude", "altitude", "physical_postcode"];

  it("splits the imported columns into those that may be cleared and those always kept", () => {
    expect(emptyCellColumns(["tax_ident", "name", "latitude", "longitude", "birth_date"], clearable)).toEqual({
      clearable: ["latitude", "longitude", "birth_date"],
      alwaysKept: ["tax_ident", "name"],
    });
  });

  it("ticking latitude ticks the file's other coordinates with it, unticking removes them together", () => {
    const inFile = ["tax_ident", "latitude", "longitude", "birth_date"];
    const ticked = toggleClearColumn(["birth_date"], "latitude", true, inFile);
    expect(ticked).toEqual(["birth_date", "latitude", "longitude"]);
    expect(toggleClearColumn(ticked, "longitude", false, inFile)).toEqual(["birth_date"]);
  });

  it("a column outside a group is ticked alone", () => {
    expect(toggleClearColumn([], "birth_date", true, ["birth_date", "latitude"])).toEqual(["birth_date"]);
  });
});
