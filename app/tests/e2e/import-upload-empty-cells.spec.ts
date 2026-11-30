import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startEstablishmentsJob } from "./fixtures";

// dbmsxy: the upload page is Simple by default: the definition's answer for empty cells, stated,
// no choice shown. Advanced lets the job answer for its whole file: Empty keeps (patch) or Empty
// clears (upsert). The job records the answer before any row is sent.

function coordinatesFile(): string {
  const file = join(mkdtempSync(join(tmpdir(), "empty-cells-")), "coordinates.csv");
  writeFileSync(file, "tax_ident,legal_unit_tax_ident,name,latitude,longitude,birth_date\n900000002,900000001,Shop,,,\n");
  return file;
}

test("Simple: the definition's answer is stated, no choice is shown, and the job keeps it", async ({ signedIn: page, e2eMarker }) => {
  const job = await startEstablishmentsJob(page, `empty-cells simple ${e2eMarker}`);
  await page.locator("#file-upload").setInputFiles(coordinatesFile());

  await expect(page.locator('[data-upload-mode-option="simple"]')).toHaveAttribute("aria-checked", "true");
  await expect(page.locator("[data-empty-cells-simple]")).toHaveText("An empty cell keeps the value already stored.");
  await expect(page.locator("[data-empty-cells]")).toHaveCount(0);

  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);
  const [stored] = await rest<{ empty_cells: string }[]>(page, `import_job?select=empty_cells&id=eq.${job.id}`);
  expect(stored).toEqual({ empty_cells: "patch" });

  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
});

test("Advanced: Empty clears is recorded for the whole job", async ({ signedIn: page, e2eMarker }) => {
  const job = await startEstablishmentsJob(page, `empty-cells advanced ${e2eMarker}`);
  await page.locator("#file-upload").setInputFiles(coordinatesFile());

  await page.locator('[data-upload-mode-option="advanced"]').click();
  await expect(page.locator('[data-empty-cells-option="patch"]')).toBeChecked();
  await page.locator('[data-empty-cells-option="upsert"]').check();

  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);
  const [stored] = await rest<{ empty_cells: string }[]>(page, `import_job?select=empty_cells&id=eq.${job.id}`);
  expect(stored).toEqual({ empty_cells: "upsert" });

  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
});
