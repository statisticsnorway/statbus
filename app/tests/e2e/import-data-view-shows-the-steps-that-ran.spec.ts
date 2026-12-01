import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Page } from "@playwright/test";
import { test, expect, rest, startEstablishmentsJob } from "./fixtures";

const definition = "establishment_for_lu_job_provided";

async function setStrategy(page: Page, strategy: string) {
  const r = await page.request.patch(`/rest/import_definition?slug=eq.${definition}`, { data: { strategy } });
  expect(r.ok(), `set strategy ${strategy}: ${r.status()}`).toBeTruthy();
}

// dbmsxy check 7: the job's data view shows the data columns of the steps that ran for the job,
// and names the skipped steps with their reason in one line above the table. A file of tax_ident,
// latitude and longitude runs the physical location step and skips postal location, activities,
// contact, statistical variables and tags (public.import_job_step).
test("the data view of a coordinates-only job shows the columns of the steps that ran", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(240_000);
  // As test 442: the definition updates existing units only, so a file without name or link is
  // accepted. The definition's strategy is restored afterwards.
  const [before] = await rest<{ strategy: string }[]>(page, `import_definition?select=strategy&slug=eq.${definition}`);
  await setStrategy(page, "update_only");
  try {
    await checkDataView(page, e2eMarker);
  } finally {
    await setStrategy(page, before.strategy);
  }
});

async function checkDataView(page: Page, e2eMarker: string) {
  const job = await startEstablishmentsJob(page, `dbmsxy data view ${e2eMarker}`);

  const file = join(mkdtempSync(join(tmpdir(), "dbmsxy-")), "coordinates.csv");
  writeFileSync(file, "tax_ident,latitude,longitude\n811545082,58.123456,8.234567\n");
  await page.locator("#file-upload").setInputFiles(file);
  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);

  await expect(async () => {
    const [state] = await rest<{ state: string }[]>(page, `import_job?select=state&id=eq.${job.id}`);
    expect(["finished", "waiting_for_review"]).toContain(state.state);
  }).toPass({ timeout: 200_000, intervals: [2000] });

  await page.goto(`/import/jobs/${job.slug}/data`);
  const notRun = page.locator("[data-import-steps-not-run]");
  await expect(notRun).toHaveText(
    "Not run: postal location, primary activity, secondary activity, contact info, statistical variables, tags (the file has none of their columns)"
  );
  const headers = page.locator("thead th");
  await expect(headers.filter({ hasText: /^Latitude$/ })).toHaveCount(1);
  const shown = (await headers.allInnerTexts()).map((h) => h.trim());
  expect(shown).toEqual(expect.arrayContaining(["Row Id", "State", "Action", "Errors", "Warnings", "Tax Ident", "Latitude", "Longitude"]));
  expect(shown.filter((h) => /Postal|Activity|Employees|Turnover|Web Address|Tag/.test(h))).toEqual([]);

  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
}
