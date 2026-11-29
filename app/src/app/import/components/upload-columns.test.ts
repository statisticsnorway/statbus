// dbmsxy: the upload names the file's columns before anything is sent; the job's source columns
// decide which are imported and which are ignored.
import {
  chooseColumnUse,
  choicesAreAdvanced,
  choicesFromJob,
  columnAnswer,
  columnUse,
  columnUseOptions,
  ignoredValidityColumns,
  importedColumnNames,
  jobMode,
  jobSourceColumns,
  refusedColumns,
  refusedColumnsMessage,
  unacknowledgedColumns,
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

describe("ignored validity columns", () => {
  it("names the file's date columns a job-dated import drops, in file order", () => {
    const columns = uploadColumns(
      ["tax_ident", "latitude", "valid_from", "valid_to", "my_notes"],
      ["tax_ident", "latitude"]
    );
    expect(ignoredValidityColumns(columns)).toEqual(["valid_from", "valid_to"]);
  });

  it("a source-dates import reads them, so none is named", () => {
    const columns = uploadColumns(["tax_ident", "valid_from", "valid_to"], ["tax_ident", "valid_from", "valid_to"]);
    expect(ignoredValidityColumns(columns)).toEqual([]);
  });
});

describe("what the import does with each column (dbmsxy, owner 2026-11-29)", () => {
  const columns = uploadColumns(
    ["tax_ident", "latitude", "longitude", "altitude", "physical_postcode", "valid_from", "my_notes"],
    ["tax_ident", "latitude", "longitude", "altitude", "physical_postcode"]
  );
  const clearable = ["latitude", "longitude", "altitude", "physical_postcode"];
  const inFile = columns.map((c) => c.name);

  it("a known column is used, one the import does not know is ignored", () => {
    expect(columns.map((c) => columnUse(c, {}))).toEqual(["use", "use", "use", "use", "use", "ignore", "ignore"]);
  });

  it("a clearable column offers use, empty-clears and ignore; an identifier is always used", () => {
    expect(columnUseOptions("physical_postcode", clearable)).toEqual(["use", "use_clears", "ignore"]);
    expect(columnUseOptions("tax_ident", clearable)).toEqual(["use"]);
  });

  it("upload waits until each column the import does not know is set to ignore", () => {
    expect(unacknowledgedColumns(columns, {})).toEqual(["valid_from", "my_notes"]);
    expect(unacknowledgedColumns(columns, { valid_from: "ignore", my_notes: "ignore" })).toEqual([]);
  });

  it("the coordinates change together", () => {
    expect(chooseColumnUse({}, "latitude", "ignore", inFile)).toEqual({
      latitude: "ignore",
      longitude: "ignore",
      altitude: "ignore",
    });
    expect(chooseColumnUse({}, "physical_postcode", "use_clears", inFile)).toEqual({ physical_postcode: "use_clears" });
  });

  it("plain use stores keep and no ignored columns", () => {
    expect(columnAnswer(columns, { valid_from: "ignore", my_notes: "ignore" })).toEqual({
      ignored_columns: null,
      empty_cells: "keep",
      empty_cells_clear_columns: null,
    });
  });

  it("a cleared postcode and ignored coordinates store per_column and the known ignored columns", () => {
    const choices = chooseColumnUse({ physical_postcode: "use_clears", my_notes: "ignore" }, "latitude", "ignore", inFile);
    expect(columnAnswer(columns, choices)).toEqual({
      ignored_columns: ["latitude", "longitude", "altitude"],
      empty_cells: "per_column",
      empty_cells_clear_columns: ["physical_postcode"],
    });
  });

  it("a job's stored answer becomes the columns' behaviours, and opens Advanced", () => {
    const choices = choicesFromJob(
      { empty_cells: "clear", empty_cells_clear_columns: null, ignored_columns: ["tax_ident"] },
      columns,
      clearable
    );
    expect(choices).toEqual({
      tax_ident: "ignore",
      latitude: "use_clears",
      longitude: "use_clears",
      altitude: "use_clears",
      physical_postcode: "use_clears",
    });
    expect(choicesAreAdvanced(choices)).toBe(true);
    expect(
      choicesAreAdvanced(choicesFromJob({ empty_cells: "keep", empty_cells_clear_columns: null, ignored_columns: null }, columns, clearable))
    ).toBe(false);
  });
});
