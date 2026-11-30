import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startEstablishmentsJob } from "./fixtures";

// dbmsxy: the upload page states the file's columns on the job (import_job.upload_columns) and the
// upload route checks the file against them, so a file with a column the import does not take
// (named "Ignored" in the preview) uploads: the column is kept in the upload table and never written.
test("a file with an ignored column uploads; the job records its whole header", async ({ signedIn: page, e2eMarker }) => {
  const comment = `dbmsxy ${e2eMarker}`;
  const job = await startEstablishmentsJob(page, comment);

  const dir = mkdtempSync(join(tmpdir(), "dbmsxy-"));
  const file = join(dir, "coordinates.csv");
  writeFileSync(file, "tax_ident,legal_unit_tax_ident,name,latitude,longitude,my_notes\n900000001,900000000,Shop,58.123456,8.234567,checked\n");
  await page.locator("#file-upload").setInputFiles(file);
  await expect(page.locator("[data-upload-columns]")).toContainText("Ignored, not columns of this import: my_notes");

  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);

  const [stored] = await rest<{ upload_columns: string[] | null }[]>(
    page,
    `import_job?select=upload_columns&id=eq.${job.id}`
  );
  expect(stored.upload_columns).toEqual(["tax_ident", "legal_unit_tax_ident", "name", "latitude", "longitude", "my_notes"]);

  const removed = await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  expect(removed.ok()).toBeTruthy();
});
