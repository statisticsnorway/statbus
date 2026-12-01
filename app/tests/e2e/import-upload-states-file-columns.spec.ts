import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startEstablishmentsJob } from "./fixtures";

// dbmsxy: the upload page states the file's columns on the job (public.import_job_column) and the
// upload route checks the file against them. A column the import does not know is never dropped
// silently (owner 2026-11-30 06:33): one warning names it, and Upload waits until the person ticks
// "Upload without them"; the file's own dates, which the job fills from its time frame, are named with the database's reason. The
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
  await expect(warning).toHaveAttribute("data-upload-columns-unknown", "my_notes");
  await expect(warning).toContainText(
    "1 column is not part of this import: my_notes. Its values will not be imported."
  );
  // The live frame's name and dates move with the year, so the expected reason reads them.
  const [live] = await rest<{ name: string; valid_from: string; valid_to: string }[]>(
    page,
    "time_frame?select=name,valid_from,valid_to&ident=eq.live"
  );
  const timeFrame = `The job takes its dates from its time frame ${live.name}, ${live.valid_from} to ${live.valid_to}`;
  const filled = page.locator("[data-upload-columns-filled-by-job]");
  await expect(filled).toHaveAttribute("data-upload-columns-filled-by-job", "valid_from,valid_to");
  await expect(filled).toHaveText(
    `${timeFrame}, so the file's valid_from and valid_to are not used.`
  );
  const uploadButton = page.getByRole("button", { name: /^Upload/ });
  await expect(uploadButton).toBeDisabled();

  await page.locator("[data-upload-without-unknown]").check();
  await expect(uploadButton).toBeEnabled();
  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await uploadButton.click();
  expect((await upload).status()).toBe(200);

  const stated = await rest<{ column_name: string; use: string; reason: string | null }[]>(
    page,
    `import_job_column?select=column_name,use,reason&job_id=eq.${job.id}&order=ordinal`
  );
  expect(stated).toEqual([
    { column_name: "tax_ident", use: "used", reason: null },
    { column_name: "legal_unit_tax_ident", use: "used", reason: null },
    { column_name: "name", use: "used", reason: null },
    { column_name: "latitude", use: "used", reason: null },
    { column_name: "longitude", use: "used", reason: null },
    { column_name: "valid_from", use: "filled_by_job", reason: timeFrame },
    { column_name: "valid_to", use: "filled_by_job", reason: timeFrame },
    { column_name: "my_notes", use: "unknown", reason: null },
  ]);

  const removed = await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  expect(removed.ok()).toBeTruthy();
});

test("a file of only this import's columns needs no confirmation", async ({ signedIn: page, e2eMarker }) => {
  const job = await startEstablishmentsJob(page, `dbmsxy known ${e2eMarker}`);
  const file = join(mkdtempSync(join(tmpdir(), "dbmsxy-")), "known.csv");
  writeFileSync(file, "tax_ident,legal_unit_tax_ident,name\n900000001,900000000,Shop\n");
  await page.locator("#file-upload").setInputFiles(file);
  await expect(page.locator("[data-upload-columns]")).toContainText("This file changes only these columns:");
  await expect(page.locator("[data-upload-columns-unknown]")).toHaveCount(0);
  await expect(page.locator("[data-upload-columns-filled-by-job]")).toHaveCount(0);
  await expect(page.getByRole("button", { name: /^Upload/ })).toBeEnabled();
  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
});
