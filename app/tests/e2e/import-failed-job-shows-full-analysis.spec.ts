import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startImportJob, LEGAL_UNITS } from "./fixtures";

// tvmtk4: a date that cannot be read fails the job only after analysis, so the jobs list shows the
// full analysis of a failed job (every row's problem found in one round), and its Processed shows
// the regular count of rows imported, 0, in red.

function mixedFile(): string {
  const file = join(mkdtempSync(join(tmpdir(), "failed-full-")), "mixed.csv");
  writeFileSync(
    file,
    "tax_ident,name,birth_date,sector_code\n" +
      "974000301,Blandet AS,01.02.1999,1110\n" +
      "974000302,,2001-02-03,1110\n" +
      "974000303,Riktig AS,2002-03-04,1110\n",
  );
  return file;
}

test("a job a date failed shows its full analysis and 0 imported in the jobs list", async ({ signedIn: page, e2eMarker }) => {
  const job = await startImportJob(page, `failed full analysis ${e2eMarker}`, LEGAL_UNITS);
  await page.locator("#file-upload").setInputFiles(mixedFile());
  const upload = page.waitForResponse((r) => r.url().includes("/api/import/upload"));
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);
  await expect
    .poll(async () => (await rest<{ state: string }[]>(page, `import_job?select=state&id=eq.${job.id}`))[0]?.state, { timeout: 120_000 })
    .toBe("failed");

  await page.goto("/import/jobs");
  const row = page.locator("tr", { has: page.locator(`a[href="/import/jobs/${job.slug}/data"]`) }).first();
  await expect(row.locator("[data-analysis-counts]")).toHaveText("1 not imported 2 err");
  await expect(row.locator('[data-processed-bar="failed"]')).toBeVisible();
  await expect(row.locator("[data-processed-count]")).toHaveText("0");

  expect((await page.request.delete(`/rest/import_job?id=eq.${job.id}`)).ok()).toBeTruthy();
});
