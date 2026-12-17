import Papa from "papaparse";

/**
 * The kinds a region code can be (public.region_kind, 5necw2), in the order the Regions page
 * explains them: regular, a place on the map; auxiliary, a real code that is no place on the map
 * (continental shelf, sea areas, air space, abroad); missing, the list's marker for an unknown region,
 * which the import stores as no region.
 */
export const REGION_KINDS = ["regular", "auxiliary", "missing"] as const;
export type RegionKind = (typeof REGION_KINDS)[number];

/** The rows below the regions that also offer the kinds, for regions a person adds. */
const ADDED_ROWS = 1000;

/**
 * The regions download (public.region_upload as CSV) as an Excel workbook of one sheet,
 * "Regions". Every cell is text, so codes such as 03 keep their leading zero when the file comes
 * back. The kind column offers the three kinds as a dropdown, refusing another word, as the
 * upload does (admin.region_upload_upsert); an empty cell keeps the stored kind.
 */
export async function buildRegionsWorkbook(csv: string) {
  const { default: ExcelJS } = await import("@protobi/exceljs");
  const rows = (
    Papa.parse(csv.replace(/^\uFEFF/, ""), {
      header: false,
      skipEmptyLines: true,
    }).data as string[][]
  ).map((row) => row.map((cell) => String(cell)));
  const workbook = new ExcelJS.Workbook();
  const sheet = workbook.addWorksheet("Regions");
  for (const row of rows)
    sheet.addRow(row.map((cell) => (cell === "" ? null : cell)));
  const header = rows[0] ?? [];
  // Each column as wide as its longest cell (a name such as "Longyearbyen arealplanområde" shows
  // whole), capped so one long name does not push the other columns off screen.
  header.forEach((_, index) => {
    const column = sheet.getColumn(index + 1);
    column.numFmt = "@";
    const longest = rows.reduce(
      (max, row) => Math.max(max, (row[index] ?? "").length),
      0
    );
    column.width = Math.min(Math.max(longest + 2, 8), 50);
  });

  const kindColumn = header.indexOf("kind") + 1;
  if (kindColumn > 0) {
    const letter = sheet.getColumn(kindColumn).letter;
    const lastRow = rows.length + ADDED_ROWS;
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    (sheet as any).dataValidations.add(`${letter}2:${letter}${lastRow}`, {
      type: "list",
      allowBlank: true,
      formulae: [`"${REGION_KINDS.join(",")}"`],
      showInputMessage: true,
      promptTitle: "Kind",
      prompt:
        "regular: a place on the map. auxiliary: a real code that is no place on the map (shelf, sea, abroad). missing: the code for an unknown region, stored as no region.",
      showErrorMessage: true,
      errorStyle: "stop",
      errorTitle: "Not a kind",
      error: `The kind is one of ${REGION_KINDS.join(", ")}, or empty to keep the stored kind.`,
    });
    sheet.getColumn(kindColumn).width = Math.max(
      sheet.getColumn(kindColumn).width ?? 0,
      12
    );
  }
  return workbook;
}

/** Sheet elements that follow ignoredErrors in the worksheet schema (CT_Worksheet order). */
const AFTER_IGNORED_ERRORS = [
  "<smartTags",
  "<drawing",
  "<legacyDrawing",
  "<picture",
  "<oleObjects",
  "<controls",
  "<webPublishItems",
  "<tableParts",
  "<extLst",
  "</worksheet>",
];

/**
 * The regions download as .xlsx bytes. Its cells are text on purpose (codes such as 03 and 11.06
 * keep their form), and the sheet says so: an ignoredErrors range marks numberStoredAsText and
 * twoDigitTextYear, so Excel flags no code cell as "Number Stored as Text" (03) or as a text date
 * with a two-digit year (11.19 reads as month.year). ExcelJS writes no
 * ignoredErrors, so it is added to the written sheet, in its place in the schema order.
 */
export async function regionsExcelBytes(csv: string): Promise<Uint8Array> {
  const { strFromU8, strToU8, unzipSync, zipSync } = await import("fflate");
  const workbook = await buildRegionsWorkbook(csv);
  const sheet = workbook.getWorksheet("Regions")!;
  const lastColumn = sheet.getColumn(Math.max(sheet.columnCount, 1)).letter;
  const lastRow = sheet.rowCount + ADDED_ROWS;
  const files = unzipSync(new Uint8Array(await workbook.xlsx.writeBuffer()));
  const path = "xl/worksheets/sheet1.xml";
  const xml = strFromU8(files[path]);
  const at = Math.min(
    ...AFTER_IGNORED_ERRORS.map((tag) => xml.indexOf(tag)).filter((i) => i >= 0)
  );
  files[path] = strToU8(
    `${xml.slice(0, at)}<ignoredErrors><ignoredError sqref="A1:${lastColumn}${lastRow}" numberStoredAsText="1" twoDigitTextYear="1"/></ignoredErrors>${xml.slice(at)}`
  );
  return zipSync(files);
}

/** The regions download as an .xlsx file. */
export async function regionsExcelBlob(csv: string): Promise<Blob> {
  const bytes = await regionsExcelBytes(csv);
  return new Blob([bytes as BlobPart], {
    type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  });
}
