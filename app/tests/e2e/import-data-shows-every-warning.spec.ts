import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startImportJob } from "./fixtures";

// xa7vcn: a row's warnings are keyed by the data column they are about, and a missing value is
// stored with an empty value: an establishment in the home country without a region is warned as
// {"physical_region_code_raw": null} (import_analyse_location). The job's data page shows every
// stored warning, as the Excel download of the same table does, and marks the cell it is about.
test("the data page shows a warning with no value and marks its cell", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(240_000);
  // The instance is set up as getting-started does (samples/norway/getting-started.sql): Norway is
  // the home country, which is what makes a missing region a warning, and Oslo (0301) is a known
  // region, so the row with it has none.
  const [setting] = await rest<{ country: { iso_2: string } | null }[]>(
    page,
    "settings?select=country(iso_2)"
  );
  expect(
    setting?.country?.iso_2,
    "public.settings names Norway as the home country (getting-started)"
  ).toBe("NO");
  expect(
    await rest<{ code: string }[]>(page, "region?select=code&code=eq.0301"),
    "region 0301 (Oslo) is loaded (getting-started)"
  ).toEqual([{ code: "0301" }]);
  const [lu] = await rest<{ ident: string }[]>(
    page,
    "external_ident?select=ident,type:external_ident_type!inner(code)&type.code=eq.tax_ident&legal_unit_id=not.is.null&limit=1"
  );
  const job = await startImportJob(page, `xa7vcn warnings ${e2eMarker}`);

  const file = join(mkdtempSync(join(tmpdir(), "xa7vcn-")), "regions.csv");
  writeFileSync(
    file,
    "tax_ident,legal_unit_tax_ident,name,physical_address_part1,physical_postcode,physical_country_iso_2,physical_region_code\n" +
      `xa7${Date.now() % 1_000_000}a,${lu.ident},Without Region ${e2eMarker},Storgata 1,0155,NO,\n` +
      `xa7${Date.now() % 1_000_000}b,${lu.ident},With Region ${e2eMarker},Storgata 2,0155,NO,0301\n`
  );
  await page.locator("#file-upload").setInputFiles(file);
  const upload = page.waitForResponse((r) =>
    r.url().includes("/api/import/upload")
  );
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);

  try {
    await expect(async () => {
      const [state] = await rest<{ state: string }[]>(
        page,
        `import_job?select=state&id=eq.${job.id}`
      );
      expect(["finished", "waiting_for_review"]).toContain(state.state);
    }).toPass({ timeout: 200_000, intervals: [2000] });

    // The stored warning the page must show: the region key with no value.
    const [{ data_table_name }] = await rest<{ data_table_name: string }[]>(
      page,
      `import_job?select=data_table_name&id=eq.${job.id}`
    );
    const stored = await rest<
      { name: string | null; warnings: Record<string, unknown> | null }[]
    >(page, `${data_table_name}?select=name,warnings&order=row_id`);
    expect(
      stored.find((r) => r.name?.startsWith("Without Region"))?.warnings
    ).toEqual({
      physical_region_code_raw: null,
    });

    await page.goto(`/import/jobs/${job.slug}/data`);
    const rowWithout = page
      .locator("tbody tr")
      .filter({ hasText: `Without Region ${e2eMarker}` });
    const rowWith = page
      .locator("tbody tr")
      .filter({ hasText: `With Region ${e2eMarker}` });
    await expect(rowWithout).toHaveCount(1, { timeout: 30_000 });
    await expect(rowWith).toHaveCount(1);
    const headers = (await page.locator("thead th").allInnerTexts()).map((h) =>
      h.trim()
    );
    const warningsCol = headers.indexOf("Warnings");
    const regionCol = headers.indexOf("Physical Region");
    expect(warningsCol, headers.join(" | ")).toBeGreaterThan(-1);
    expect(regionCol, headers.join(" | ")).toBeGreaterThan(-1);

    // The warning shows: compact, it says the value is missing; expanded, it names its column.
    const warningCell = rowWithout.locator("td").nth(warningsCol);
    await expect(warningCell).toContainText(/missing/i);
    await warningCell
      .getByText(/missing/i)
      .first()
      .click();
    await expect(warningCell).toContainText("physical_region_code");

    // The cell the warning is about is marked in that row, and not in a row without the warning.
    await expect(
      rowWithout.locator("td").nth(regionCol).locator("[data-cell-warning]")
    ).toHaveCount(1);
    await expect(
      rowWith.locator("td").nth(regionCol).locator("[data-cell-warning]")
    ).toHaveCount(0);
  } finally {
    await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  }
});
