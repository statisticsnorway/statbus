import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Page } from "@playwright/test";
import { test, expect, rest, startImportJob } from "./fixtures";

// dbmsxy check 7: the job's data view shows the data columns of the steps that ran for the job,
// and names the skipped steps with their reason in one line above the table. A file of tax_ident,
// latitude and longitude runs the physical location step and skips postal location, activities,
// contact, statistical variables and tags (public.import_job_step).
test("the data view of a coordinates-only job shows the columns of the steps that ran", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(240_000);
  await checkDataView(page, e2eMarker);
});

async function checkDataView(page: Page, e2eMarker: string) {
  const job = await startImportJob(page, `dbmsxy data view ${e2eMarker}`);

  const file = join(mkdtempSync(join(tmpdir(), "dbmsxy-")), "coordinates.csv");
  writeFileSync(file, "tax_ident,latitude,longitude\n811545082,58.123456,8.234567\n");
  await page.locator("#file-upload").setInputFiles(file);
  // As test 442: the job updates existing units only, so a file without name or link is accepted.
  // Which units a job may touch is its own choice, under Advanced (owner 2026-12-02 13:44).
  await page.locator('[data-upload-mode-option="advanced"]').click();
  await page.locator('[data-units-option="update_only"]').check();
  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);

  await expect(async () => {
    const [state] = await rest<{ state: string }[]>(page, `import_job?select=state&id=eq.${job.id}`);
    expect(["finished", "waiting_for_review"]).toContain(state.state);
  }).toPass({ timeout: 200_000, intervals: [2000] });

  await page.goto(`/import/jobs/${job.slug}/data`);
  // The steps not run sit behind the header's (i) beside 'Steps: N run, M not run' (tvmtk4 check 6).
  await page.getByRole("button", { name: "Which steps did not run" }).click();
  await expect(
    page.getByText(
      "Not run: postal location, primary activity, secondary activity, contact info, statistical variables, tags (the file has none of their columns)",
      { exact: true }
    )
  ).toBeVisible();
  const headers = page.locator("thead th");
  await expect(headers.filter({ hasText: /^Latitude$/ })).toHaveCount(1);
  const shown = (await headers.allInnerTexts()).map((h) => h.trim());
  expect(shown).toEqual(expect.arrayContaining(["Row Id", "State", "Action", "Errors", "Warnings", "Tax Ident", "Latitude", "Longitude"]));
  expect(shown.filter((h) => /Postal|Activity|Employees|Turnover|Web Address|Tag/.test(h))).toEqual([]);

  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
}
