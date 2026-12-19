import * as XLSX from "xlsx";
import { test, expect, rest, regionWithUnits } from "./fixtures";
import { EXPORT_PRESETS, columnsParam } from "@/app/search/export/export-columns";
import { createCsvToXlsxConverter, exportFieldTypes } from "@/app/search/export/xlsx-stream";

// afs5jm: a download of only some columns (a preset, or Customize columns) carries exactly those
// columns, in the export's order, and the same rows as the full download of the same filter, in CSV
// and in Excel. The legal units of one region keep the files small: the instance's smallest region
// holding some (regionWithUnits), set by the first test that runs.
let FILTER = "";
test.beforeEach(async ({ signedIn: page }) => {
  FILTER ||= `unit_type=in.(legal_unit)&physical_region_path=cd.${await regionWithUnits(page, "legal_unit")}&order=name.asc`;
});

async function codes(page: import("@playwright/test").Page) {
  const idents = await rest<{ code: string }[]>(page, "external_ident_type_enabled?select=code&order=priority,code");
  const stats = await rest<{ code: string }[]>(page, "stat_definition_enabled?select=code&order=priority,code");
  return { externalIdentCodes: idents.map((r) => r.code), statCodes: stats.map((r) => r.code) };
}

/** Header and data rows of a download, CSV or Excel, through the real export route. */
async function download(
  page: import("@playwright/test").Page,
  format: "csv" | "xlsx",
  columns: string | null,
  statCodes: ReadonlyArray<string>
) {
  const params = new URLSearchParams(FILTER);
  if (columns !== null) params.set("columns", columns);
  const response = await page.request.get(`/api/search/export?${params}`);
  expect(response.status(), await response.text().catch(() => "")).toBe(200);
  const csv = await response.body();
  if (format === "csv") {
    const rows = XLSX.utils.sheet_to_json<string[]>(
      XLSX.read(csv.toString("utf-8"), { type: "string", raw: true }).Sheets.Sheet1,
      { header: 1, defval: "" }
    );
    return { header: rows[0] as string[], rows: rows.length - 1 };
  }
  // Excel: the route streams CSV and the browser writes the workbook from it with this converter
  // (xlsx-stream.ts); the test writes it the same way and reads the workbook back.
  const output: Uint8Array[] = [];
  const converter = createCsvToXlsxConverter({
    fieldTypes: exportFieldTypes([...statCodes]),
    onOutput: (chunk) => output.push(chunk),
    compressor: "fflate",
  });
  converter.push(new Uint8Array(csv));
  await converter.ready();
  await converter.end();
  const book = XLSX.read(Buffer.concat(output.map((chunk) => Buffer.from(chunk))), { type: "buffer" });
  const rows = XLSX.utils.sheet_to_json<string[]>(book.Sheets[book.SheetNames[0]], { header: 1, defval: "" });
  return { header: rows[0] as string[], rows: rows.length - 1 };
}

test("each preset and a custom choice download exactly their columns, in export order, with the full download's rows", async ({
  signedIn: page,
}) => {
  const installation = await codes(page);
  for (const format of ["csv", "xlsx"] as const) {
    const full = await download(page, format, null, installation.statCodes);
    expect(full.rows).toBeGreaterThan(0);
    const inExportOrder = (names: string[]) => full.header.filter((name) => names.includes(name));

    for (const preset of EXPORT_PRESETS.filter((p) => p.columns !== null)) {
      const asked = preset.columns!(installation);
      const got = await download(page, format, columnsParam(asked), installation.statCodes);
      expect(got.header, `${preset.label} ${format}`).toEqual(inExportOrder(asked));
      expect(got.rows, `${preset.label} ${format}`).toBe(full.rows);
    }

    const custom = ["turnover", "name", "physical_postcode", ...installation.externalIdentCodes].filter(
      (name) => full.header.includes(name)
    );
    const got = await download(page, format, columnsParam(custom), installation.statCodes);
    expect(got.header).toEqual(inExportOrder(custom));
    expect(got.rows).toBe(full.rows);
  }
});

test("the full download is unchanged: no columns= gives every column", async ({ signedIn: page }) => {
  const installation = await codes(page);
  const full = await download(page, "csv", null, installation.statCodes);
  expect(full.header.slice(0, installation.externalIdentCodes.length)).toEqual(installation.externalIdentCodes);
  expect(full.header.slice(-installation.statCodes.length)).toEqual(installation.statCodes);
  const response = await page.request.get(`/api/search/export?${FILTER}&columns=colour`);
  expect(response.status()).toBe(400);
  expect(await response.text()).toContain("Unknown export column: colour");
});
