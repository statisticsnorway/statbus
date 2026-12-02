import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startImportJob } from "./fixtures";

// dbmsxy (owner 2026-12-02 13:44): which units a job may touch is the job's choice, under Advanced on the
// upload page, on the one definition. Simple states the definition's (Create and update). A file of
// identifier and coordinates, without names, is refused by Create and update and imported by Update only.

function coordinatesFile(): string {
  const file = join(mkdtempSync(join(tmpdir(), "units-")), "coordinates.csv");
  writeFileSync(file, "tax_ident,latitude,longitude\n811545082,58.123456,8.234567\n");
  return file;
}

test("Simple states Create and update; Advanced's Update only imports a file without names", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const job = await startImportJob(page, `units update-only ${e2eMarker}`);
  await page.locator("#file-upload").setInputFiles(coordinatesFile());

  await expect(page.locator("[data-units-simple]")).toHaveText("Creates units the register lacks and updates the others.");
  await expect(page.locator("[data-units]")).toHaveCount(0);

  await page.locator('[data-upload-mode-option="advanced"]').click();
  await expect(page.locator('[data-units-option="insert_or_update"]')).toBeChecked();
  await page.locator('[data-units-option="update_only"]').check();

  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);
  const [stored] = await rest<{ strategy: string }[]>(page, `import_job?select=strategy&id=eq.${job.id}`);
  expect(stored).toEqual({ strategy: "update_only" });

  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
});
