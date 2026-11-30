import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startEstablishmentsJob } from "./fixtures";

// dbmsxy: the upload page states the file's columns on the job (public.import_job_column) and the
// upload route checks the file against them. A column the import does not know is never dropped
// silently (owner 2026-11-30 06:33): one warning names it, and Upload waits until the person ticks
// "Upload without them"; the file's own dates, which the job does not read, are named as such. The
// column is then kept in the upload table and never written.
test("a file with unknown columns uploads only after the person confirms; the job records its whole header", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const job = await startEstablishmentsJob(page, `dbmsxy ${e2eMarker}`);

  const dir = mkdtempSync(join(tmpdir(), "dbmsxy-"));
  const file = join(dir, "coordinates.csv");
  writeFileSync(
    file,
    "tax_ident,legal_unit_tax_ident,name,latitude,longitude,valid_from,valid_to,my_notes\n" +
      "900000001,900000000,Shop,58.123456,8.234567,2026-11-07,infinity,checked\n"
  );
  await page.locator("#file-upload").setInputFiles(file);

  const warning = page.locator("[data-upload-columns-unknown]");
  await expect(warning).toHaveAttribute("data-upload-columns-unknown", "valid_from,valid_to,my_notes");
  await expect(warning).toContainText("3 columns are not part of this import");
  await expect(page.locator("[data-upload-columns-unread-dates]")).toContainText(
    "The job takes its dates from its time frame, so the file's valid_from and valid_to are not used."
  );
  const uploadButton = page.getByRole("button", { name: /^Upload/ });
  await expect(uploadButton).toBeDisabled();

  await page.locator("[data-upload-without-unknown]").check();
  await expect(uploadButton).toBeEnabled();
  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await uploadButton.click();
  expect((await upload).status()).toBe(200);

  const stated = await rest<{ column_name: string; use: string }[]>(
    page,
    `import_job_column?select=column_name,use&job_id=eq.${job.id}&order=ordinal`
  );
  expect(stated).toEqual([
    { column_name: "tax_ident", use: "used" },
    { column_name: "legal_unit_tax_ident", use: "used" },
    { column_name: "name", use: "used" },
    { column_name: "latitude", use: "used" },
    { column_name: "longitude", use: "used" },
    { column_name: "valid_from", use: "filled_by_job" },
    { column_name: "valid_to", use: "filled_by_job" },
    { column_name: "my_notes", use: "unknown" },
  ]);

  const removed = await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  expect(removed.ok()).toBeTruthy();
});

test("a file of only this import's columns needs no confirmation", async ({ signedIn: page, e2eMarker }) => {
  const job = await startEstablishmentsJob(page, `dbmsxy known ${e2eMarker}`);
  const file = join(mkdtempSync(join(tmpdir(), "dbmsxy-")), "known.csv");
  writeFileSync(file, "tax_ident,legal_unit_tax_ident,name\n900000001,900000000,Shop\n");
  await page.locator("#file-upload").setInputFiles(file);
  await expect(page.locator("[data-upload-columns]")).toContainText("This file changes these columns");
  await expect(page.locator("[data-upload-columns-unknown]")).toHaveCount(0);
  await expect(page.getByRole("button", { name: /^Upload/ })).toBeEnabled();
  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
});
