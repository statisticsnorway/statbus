import { writeFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startEstablishmentsJob } from "./fixtures";

// 2tsdqp: an establishment of a legal unit takes its sector and legal form from its legal unit, so
// an upload for establishments of legal units whose file has those columns is refused on the upload
// page, naming them, before anything is sent. Analysis refuses a sector code too (test 430), for
// uploads that do not pass this page.
test("the upload page refuses a sector and a legal form column for establishments of legal units", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const comment = `2tsdqp ${e2eMarker}`;
  const job = await startEstablishmentsJob(page, comment);

  const dir = mkdtempSync(join(tmpdir(), "2tsdqp-"));
  const file = join(dir, "establishments.csv");
  writeFileSync(
    file,
    "tax_ident,legal_unit_tax_ident,name,sector_code,legal_form_code\n900000001,900000000,Shop,1110,AS\n"
  );
  await page.locator("#file-upload").setInputFiles(file);

  const refusal = page.locator("[data-refused-columns]");
  await expect(refusal).toHaveAttribute("data-refused-columns", "sector_code,legal_form_code");
  await expect(refusal).toContainText(
    "This file has the columns sector_code, legal_form_code. An establishment of a legal unit takes them from its legal unit."
  );
  await expect(page.locator("[data-upload-columns]")).toContainText("This file changes only these columns:");
  await expect(page.locator("[data-upload-columns] span.bg-blue-100")).toHaveText([
    "tax_ident",
    "legal_unit_tax_ident",
    "name",
  ]);
  await expect(page.getByRole("button", { name: /^Upload/ })).toBeDisabled();

  const [stored] = await rest<{ state: string }[]>(page, `import_job?select=state&id=eq.${job.id}`);
  expect(stored.state).toBe("waiting_for_upload");
  const statedColumns = await rest<{ column_name: string }[]>(
    page,
    `import_job_column?select=column_name&job_id=eq.${job.id}`
  );
  expect(statedColumns).toEqual([]);

  const removed = await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  expect(removed.ok()).toBeTruthy();
});
