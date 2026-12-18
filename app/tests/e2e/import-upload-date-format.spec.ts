import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, startImportJob } from "./fixtures";

// tvmtk4: Simple states the definition's date form in one plain line and offers no choice.
// Advanced lets the job choose the form of every date in its file from a list.

function datesFile(): string {
  const file = join(mkdtempSync(join(tmpdir(), "date-format-")), "dates.csv");
  writeFileSync(file, "tax_ident,legal_unit_tax_ident,name,birth_date\n900000002,900000001,Shop,2010-08-17\n");
  return file;
}

test("Simple states the date form in one line; Advanced shows the list of forms", async ({ signedIn: page, e2eMarker }) => {
  const job = await startImportJob(page, `date-format ${e2eMarker}`);
  await page.locator("#file-upload").setInputFiles(datesFile());

  await expect(page.locator('[data-upload-mode-option="simple"]')).toHaveAttribute("aria-checked", "true");
  await expect(page.locator("[data-date-format-simple]")).toHaveText("Dates are written year-month-day, like 2010-08-17.");
  await expect(page.locator("[data-date-format]")).toHaveCount(0);

  await page.locator('[data-upload-mode-option="advanced"]').click();
  await expect(page.locator("[data-date-format-simple]")).toHaveCount(0);
  await expect(page.locator("[data-date-format-option]")).toHaveText([
    "year-month-day, like 2010-08-17",
    "day.month.year, like 17.08.2010",
    "day/month/year, like 17/08/2010",
    "month/day/year, like 08/17/2010",
  ]);

  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
});
