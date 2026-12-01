// dbmsxy: the upload page shows what the database answers for each column of the file
// (public.import_job_preview_columns); these helpers only turn its rows into the view.
import {
  emptyValuesLine,
  fileDatesMessage,
  headerNames,
  jobPeriodLine,
  previewTableColumns,
  jobMode,
  refusedColumns,
  refusedColumnsMessage,
  unknownColumnsMessage,
  uploadColumnsView,
  type PreviewColumn,
} from "./upload-columns";

const row = (
  ordinal: number,
  column_name: string,
  use: PreviewColumn["use"],
  reason: string | null = null
): PreviewColumn => ({
  ordinal,
  column_name,
  use,
  data_column: use === "used" ? `${column_name}_raw` : null,
  reason,
});

const timeFrame = "The job takes its dates from its time frame live";

const answer: PreviewColumn[] = [
  row(1, "tax_ident", "used"),
  row(2, "hjemmeside", "ignored"),
  row(3, "valid_from", "filled_by_job", timeFrame),
  row(4, "valid_to", "filled_by_job", timeFrame),
  row(5, "employees", "unknown", "Statistical variable employees is disabled"),
  row(6, "my_notes", "unknown"),
  row(7, "sector_code", "used"),
];

describe("upload columns view", () => {
  it("sorts the database's answer into used, ignored and not taken, in file order", () => {
    expect(uploadColumnsView([...answer].reverse())).toEqual({
      used: ["tax_ident", "sector_code"],
      ignored: ["hjemmeside"],
      unknown: [
        { name: "valid_from", reason: null },
        { name: "valid_to", reason: null },
        { name: "employees", reason: "Statistical variable employees is disabled" },
        { name: "my_notes", reason: null },
      ],
      fileDates: ["valid_from", "valid_to"],
    });
  });

  it("leaves out columns named elsewhere, such as a refused one", () => {
    expect(uploadColumnsView(answer, ["sector_code"]).used).toEqual(["tax_ident"]);
  });

  it("names every column the import does not take in one warning, the file's dates among them", () => {
    expect(unknownColumnsMessage(uploadColumnsView(answer).unknown)).toBe(
      "4 columns are not part of this import: valid_from, valid_to, employees (Statistical variable employees is disabled), my_notes. " +
        "Their values will not be imported."
    );
    expect(unknownColumnsMessage([{ name: "my_notes", reason: null }])).toBe(
      "1 column is not part of this import: my_notes. Its values will not be imported."
    );
  });

  it("says where the data is placed, in the frame's words, or between the job's own dates", () => {
    expect(jobPeriodLine({ frame: "Live frame (2026)", period: "2026-01-01 – Present" })).toBe(
      "The data in this import is placed in the Live frame (2026), 2026-01-01 – Present."
    );
    expect(jobPeriodLine({ frame: null, period: "2026-01-01 – 2026-12-31" })).toBe(
      "The data in this import is valid 2026-01-01 – 2026-12-31."
    );
  });

  it("explains the file's dates and names the import that reads them, when there is one", () => {
    const live = { frame: "Live frame (2026)", period: "2026-01-01 – Present" };
    expect(fileDatesMessage(["valid_from", "valid_to"], live, "Establishments for LU (Source Dates)")).toBe(
      "The file's dates: valid_from and valid_to are not used, because the data in this import is placed in the Live frame (2026). " +
        'To use the file\'s own dates, choose the import "Establishments for LU (Source Dates)".'
    );
    expect(fileDatesMessage(["valid_until"], live, null)).toBe(
      "The file's dates: valid_until is not used, because the data in this import is placed in the Live frame (2026)."
    );
  });

  it("says what an empty value does", () => {
    expect(emptyValuesLine("patch")).toBe("Empty values change nothing.");
    expect(emptyValuesLine("upsert")).toBe("Empty values clear the stored value.");
  });

  it("marks the columns the import does not take in the preview, and leaves them out once confirmed", () => {
    const header = ["tax_ident", "name", "valid_from", "my_notes"];
    expect(previewTableColumns(header, ["valid_from", "my_notes"], false)).toEqual([
      { index: 0, name: "tax_ident", notTaken: false },
      { index: 1, name: "name", notTaken: false },
      { index: 2, name: "valid_from", notTaken: true },
      { index: 3, name: "my_notes", notTaken: true },
    ]);
    expect(previewTableColumns(header, ["valid_from", "my_notes"], true)).toEqual([
      { index: 0, name: "tax_ident", notTaken: false },
      { index: 1, name: "name", notTaken: false },
    ]);
  });

  it("sends the header trimmed, blank header cells dropped", () => {
    expect(headerNames([" tax_ident ", "Name", ""])).toEqual(["tax_ident", "Name"]);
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
