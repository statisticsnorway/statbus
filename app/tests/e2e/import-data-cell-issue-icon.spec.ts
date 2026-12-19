import { test, expect, rest } from "./fixtures";
import type { Locator } from "@playwright/test";

// gwn5mm: a cell that a row's warning or error is keyed to shows a triangle that opens that row's
// message for that column (warnings and errors are jsonb keyed by data column). A unit's later
// rows carry its founding row's warning or error keyed by founding_row_id, so their Founding Row
// Id cell has the icon: amber for a warning, red for an error.
test("a cell a warning or error is keyed to opens its message from an icon", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(300_000);
  const [definition] = await rest<{ id: number }[]>(
    page,
    "import_definition?select=id&slug=eq.legal_unit_source_dates"
  );
  const created = await page.request.post("/rest/import_job", {
    headers: { Prefer: "return=representation" },
    data: {
      definition_id: definition.id,
      review: "always",
      edit_comment: `gwn5mm icon ${e2eMarker}`,
    },
  });
  expect(created.ok(), await created.text()).toBeTruthy();
  const [job] = (await created.json()) as { id: number; slug: string }[];

  // Tax idents unique to this run that pass the tax_ident rule: 9 digits, the last a Mod 11 check
  // digit (weights 2 to 7 from the right).
  const taxIdent = (body: number) => {
    const digits = String(body).padStart(8, "0");
    const sum = [...digits]
      .reverse()
      .reduce((s, d, i) => s + Number(d) * (2 + (i % 6)), 0);
    const check = (11 - (sum % 11)) % 11;
    return check === 10 ? null : `${digits}${check}`;
  };
  const idents: string[] = [];
  for (let b = 90_000_000 + (Date.now() % 1_000_000) * 4; idents.length < 2; b++) {
    const ident = taxIdent(b);
    if (ident) idents.push(ident);
  }
  const [a, b] = idents;
  await page.goto(`/import/upload/${job.slug}`);
  await page.locator('input[type="file"]').setInputFiles({
    name: "units.csv",
    mimeType: "text/csv",
    buffer: Buffer.from(
      "tax_ident,name,valid_from,valid_to,physical_address_part1,physical_postcode,physical_country_iso_2,physical_region_code\n" +
        // Unit A: founding row 1 warns (no region); rows 2-3 carry it.
        `${a},A founding ${e2eMarker},2023-01-01,2023-12-31,Storgata 1,0155,NO,\n` +
        `${a},A 2024 ${e2eMarker},2024-01-01,2024-12-31,Storgata 1,0155,NO,0301\n` +
        `${a},A 2025 ${e2eMarker},2025-01-01,infinity,Storgata 1,0155,NO,0301\n` +
        // Unit B: founding row 4 has no name (error); row 5 carries it.
        `${b},,2023-01-01,2023-12-31,Storgata 2,0155,NO,0301\n` +
        `${b},B 2024 ${e2eMarker},2024-01-01,infinity,Storgata 2,0155,NO,0301\n`,
      "utf-8"
    ),
  });
  await page.getByRole("button", { name: /^Upload/ }).click();
  await expect(async () => {
    const [j] = await rest<{ state: string }[]>(
      page,
      `import_job?select=state&id=eq.${job.id}`
    );
    expect(j.state).toBe("waiting_for_review");
  }).toPass({ timeout: 240_000, intervals: [2000] });

  // The stored issues the page must mark: rows 2-3 carry row 1's warning, row 5 row 4's error,
  // each keyed by founding_row_id.
  const [{ data_table_name }] = await rest<{ data_table_name: string }[]>(
    page,
    `import_job?select=data_table_name&id=eq.${job.id}`
  );
  const stored = await rest<
    { row_id: number; errors: object | null; warnings: object | null }[]
  >(page, `${data_table_name}?select=row_id,errors,warnings&order=row_id`);
  expect(stored).toHaveLength(5);
  for (const r of stored.filter((s) => [2, 3].includes(s.row_id)))
    expect(r.warnings).toHaveProperty("founding_row_id");
  expect(stored.find((s) => s.row_id === 5)?.errors).toHaveProperty(
    "founding_row_id"
  );

  await page.goto(`/import/jobs/${job.slug}/data`);
  const rows = page.locator("tbody tr");
  await expect(rows.filter({ hasText: `A 2025 ${e2eMarker}` })).toHaveCount(1, {
    timeout: 30_000,
  });
  const headers = (await page.locator("thead th").allInnerTexts()).map((h) =>
    h.trim()
  );
  const foundingCol = headers.indexOf("Founding Row Id");
  expect(foundingCol, headers.join(" | ")).toBeGreaterThan(-1);
  const foundingCell = (text: string) =>
    rows.filter({ hasText: text }).locator("td").nth(foundingCol);

  const opens = async (cell: Locator, label: string, message: string) => {
    const icon = cell.getByRole("button", { name: label });
    await expect(icon).toBeVisible();
    await icon.click();
    await expect(page.getByRole("dialog")).toContainText(message);
    await page.keyboard.press("Escape");
  };
  for (const text of [`A 2024 ${e2eMarker}`, `A 2025 ${e2eMarker}`]) {
    await opens(
      foundingCell(text),
      "Warning for Founding Row Id",
      "Warning propagated from founding row 1"
    );
  }
  await opens(
    foundingCell(`B 2024 ${e2eMarker}`),
    "Error for Founding Row Id",
    "Error propagated from row 4"
  );
});
