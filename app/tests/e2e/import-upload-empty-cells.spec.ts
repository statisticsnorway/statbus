import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startEstablishmentsJob } from "./fixtures";

// dbmsxy: Simple imports as today (an empty cell keeps the stored value, no choice shown);
// Advanced shows what an empty cell does, down to each column, offering only the columns an import
// can clear (public.clearable_columns) and ticking the coordinates together.

function coordinatesFile(): string {
  const file = join(mkdtempSync(join(tmpdir(), "empty-cells-")), "coordinates.csv");
  writeFileSync(file, "tax_ident,name,latitude,longitude,birth_date\n900000002,Shop,,,\n");
  return file;
}

test("Simple: no empty-cell choice is shown, and the job keeps stored values", async ({ signedIn: page, e2eMarker }) => {
  const job = await startEstablishmentsJob(page, `empty-cells simple ${e2eMarker}`);
  await page.locator("#file-upload").setInputFiles(coordinatesFile());

  await expect(page.locator("[data-empty-cells-simple]")).toHaveText("An empty cell keeps the value already stored.");
  await expect(page.locator("[data-empty-cells]")).toHaveCount(0);

  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);
  const [stored] = await rest<{ empty_cells: string; empty_cells_clear_columns: string[] | null }[]>(
    page,
    `import_job?select=empty_cells,empty_cells_clear_columns&id=eq.${job.id}`
  );
  expect(stored).toEqual({ empty_cells: "keep", empty_cells_clear_columns: null });

  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
});

test("Advanced per column: only clearable columns are offered, coordinates tick together, the job records the choice", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const job = await startEstablishmentsJob(page, `empty-cells advanced ${e2eMarker}`);
  await page.locator("#file-upload").setInputFiles(coordinatesFile());

  await page.locator("[data-upload-advanced]").click();
  await page.getByLabel("clears the value only in the columns ticked here").check();
  const offered = await page.locator("[data-clear-column]").evaluateAll((boxes) =>
    boxes.map((box) => box.getAttribute("data-clear-column"))
  );
  expect(offered).toEqual(["latitude", "longitude", "birth_date"]);
  await expect(page.locator("[data-always-kept]")).toHaveText("Always kept: tax_ident, name");
  await expect(page.getByRole("button", { name: /^Upload/ })).toBeDisabled();

  await page.locator('[data-clear-column="latitude"]').check();
  await expect(page.locator('[data-clear-column="longitude"]')).toBeChecked();

  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);
  const [stored] = await rest<{ empty_cells: string; empty_cells_clear_columns: string[] | null }[]>(
    page,
    `import_job?select=empty_cells,empty_cells_clear_columns&id=eq.${job.id}`
  );
  expect(stored).toEqual({ empty_cells: "per_column", empty_cells_clear_columns: ["latitude", "longitude"] });

  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
});
