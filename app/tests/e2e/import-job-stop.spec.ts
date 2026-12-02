import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Page } from "@playwright/test";
import { test, expect, rest, startImportJob, LEGAL_UNITS } from "./fixtures";
import { stoppedJobText } from "../../src/app/import/jobs/stop-job";

// hzxry8: a person stops a running import job at once, from the job list or the job page. The job
// is stopped, the rows of the batches already written stay, and both pages say who stopped it and
// how many rows it imported.

type JobRow = {
  id: number;
  slug: string;
  state: string;
  imported_rows: number | null;
  stopped_by_user_id: number | null;
};

async function uploadLargeFile(page: Page, comment: string, rows: number) {
  const job = await startImportJob(page, comment, LEGAL_UNITS);
  const lines = ["tax_ident,name"];
  for (let i = 1; i <= rows; i++) {
    lines.push(
      `${String((job.id % 90) + 10)}${String(i).padStart(7, "0")},Stop ${job.id} unit ${i}`
    );
  }
  const file = join(mkdtempSync(join(tmpdir(), "hzxry8-")), "units.csv");
  writeFileSync(file, lines.join("\n") + "\n");
  await page.locator("#file-upload").setInputFiles(file);
  const upload = page.waitForResponse((r) =>
    r.url().includes("/api/import/upload")
  );
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);
  return job;
}

async function jobRow(page: Page, id: number): Promise<JobRow> {
  const [row] = await rest<JobRow[]>(
    page,
    `import_job?select=id,slug,state,imported_rows,stopped_by_user_id&id=eq.${id}`
  );
  return row;
}

async function waitFor(
  page: Page,
  id: number,
  ready: (row: JobRow) => boolean
) {
  await expect(async () => {
    expect(ready(await jobRow(page, id))).toBe(true);
  }).toPass({ timeout: 200_000, intervals: [500] });
}

test("a job stopped from the job list during processing keeps what it wrote", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(300_000);
  const job = await uploadLargeFile(page, `hzxry8 list ${e2eMarker}`, 30_000);
  await waitFor(
    page,
    job.id,
    (r) => r.state === "processing_data" && (r.imported_rows ?? 0) > 0
  );

  await page.goto(`/import/jobs`);
  // The list shows each job by its id.
  const row = page.locator("tbody tr").filter({
    has: page.getByRole("cell", { name: String(job.id), exact: true }),
  });
  await row.getByRole("button", { name: "Open menu" }).click();
  page.once("dialog", (dialog) => dialog.accept());
  await page.locator("[data-job-stop]").click();

  await waitFor(page, job.id, (r) => r.state === "stopped");
  const stopped = await jobRow(page, job.id);
  expect(stopped.imported_rows).toBeGreaterThan(0);
  expect(stopped.imported_rows).toBeLessThan(30_000);
  const expected = stoppedJobText("E2E Admin", stopped.imported_rows);
  await expect(row.locator("[data-job-stopped]")).toHaveText(expected);
  await page.screenshot({
    path: `test-results/hzxry8-list-${test.info().project.name}.png`,
  });

  await page.goto(`/import/jobs/${job.slug}/data`);
  await expect(page.locator("[data-job-stopped]")).toHaveText(expected);
  await expect(page.locator("[data-job-stop]")).toHaveCount(0);
  await page.screenshot({
    path: `test-results/hzxry8-page-${test.info().project.name}.png`,
  });
});

test("a job stopped from its page during analysis writes nothing", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(300_000);
  const job = await uploadLargeFile(page, `hzxry8 page ${e2eMarker}`, 30_000);
  await waitFor(page, job.id, (r) => r.state === "analysing_data");

  await page.goto(`/import/jobs/${job.slug}/data`);
  page.once("dialog", (dialog) => dialog.accept());
  await page.locator("[data-job-stop]").click();

  await waitFor(page, job.id, (r) => r.state === "stopped");
  const stopped = await jobRow(page, job.id);
  expect(stopped.imported_rows ?? 0).toBe(0);
  await expect(page.locator("[data-job-stopped]")).toHaveText(
    stoppedJobText("E2E Admin", 0)
  );
});
