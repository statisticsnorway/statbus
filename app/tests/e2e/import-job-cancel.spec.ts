import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Page } from "@playwright/test";
import { test, expect, rest, startImportJob, LEGAL_UNITS } from "./fixtures";
import { cancelledJobText } from "../../src/app/import/jobs/cancel-job";

// hzxry8, gvbvh2: a person cancels a running import job at once, from the job list or the job page.
// The job is cancelled (state stopped), the rows of the batches already written stay, both pages say
// who cancelled it and how many rows it imported, the list links it to its data page, the job page
// offers Clone to run it again, and the Import link's running indicator clears without a reload.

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
      `${String((job.id % 90) + 10)}${String(i).padStart(7, "0")},Cancel ${job.id} unit ${i}`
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

/** The top bar's Import link: data-nav-running says whether it shows running work. */
function importNavLink(page: Page) {
  return page.locator("a[data-nav-running]").filter({ hasText: "Import" });
}

test("a job cancelled from the job list during processing keeps what it wrote", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(300_000);
  const job = await uploadLargeFile(page, `gvbvh2 list ${e2eMarker}`, 30_000);
  await waitFor(
    page,
    job.id,
    (r) => r.state === "processing_data" && (r.imported_rows ?? 0) > 0
  );

  await page.goto(`/import/jobs`);
  await expect(importNavLink(page)).toHaveAttribute("data-nav-running", "true");
  // The list shows each job by its id.
  const row = page.locator("tbody tr").filter({
    has: page.getByRole("cell", { name: String(job.id), exact: true }),
  });
  await row.getByRole("button", { name: "Open menu" }).click();
  await expect(page.locator("[data-job-cancel]")).toHaveText("Cancel");
  page.once("dialog", (dialog) => dialog.accept());
  await page.locator("[data-job-cancel]").click();

  await waitFor(page, job.id, (r) => r.state === "stopped");
  const cancelled = await jobRow(page, job.id);
  expect(cancelled.imported_rows).toBeGreaterThan(0);
  expect(cancelled.imported_rows).toBeLessThan(30_000);
  const expected = cancelledJobText("E2E Admin", cancelled.imported_rows);
  await expect(row.locator("[data-job-cancelled]")).toHaveText(expected);
  // The status of a cancelled job links to its data page, as a finished job's does.
  await expect(
    row.locator(`a[href="/import/jobs/${job.slug}/data"]`, {
      hasText: "Cancelled",
    })
  ).toBeVisible();
  // No other import runs: the indicator clears on this page, without a reload.
  await expect(importNavLink(page)).toHaveAttribute(
    "data-nav-running",
    "false",
    { timeout: 15_000 }
  );
  await page.screenshot({
    path: `../tmp/gvbvh2-list-${test.info().project.name}.png`,
  });

  await row
    .locator(`a[href="/import/jobs/${job.slug}/data"]`, {
      hasText: "Cancelled",
    })
    .click();
  await expect(page).toHaveURL(new RegExp(`/import/jobs/${job.slug}/data$`));
  await expect(page.locator("[data-job-cancelled]")).toContainText(expected);
  await expect(page.locator("[data-job-cancel]")).toHaveCount(0);
  await page.screenshot({
    path: `../tmp/gvbvh2-page-${test.info().project.name}.png`,
  });
  // Clone runs the import again: the button opens the palette on this job's Clone items.
  await page.locator("[data-job-clone]").click();
  await expect(
    page.getByRole("option", { name: /Clone settings and upload/ })
  ).toBeVisible();
  await page.screenshot({
    path: `../tmp/gvbvh2-clone-${test.info().project.name}.png`,
  });
});

test("a job cancelled from its page during analysis writes nothing", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(300_000);
  const job = await uploadLargeFile(page, `gvbvh2 page ${e2eMarker}`, 30_000);
  await waitFor(page, job.id, (r) => r.state === "analysing_data");

  await page.goto(`/import/jobs/${job.slug}/data`);
  await expect(page.locator("[data-job-cancel]")).toHaveText("Cancel import");
  page.once("dialog", (dialog) => dialog.accept());
  await page.locator("[data-job-cancel]").click();

  await waitFor(page, job.id, (r) => r.state === "stopped");
  const cancelled = await jobRow(page, job.id);
  expect(cancelled.imported_rows ?? 0).toBe(0);
  await expect(page.locator("[data-job-cancelled]")).toContainText(
    cancelledJobText("E2E Admin", 0)
  );
  await expect(importNavLink(page)).toHaveAttribute(
    "data-nav-running",
    "false",
    { timeout: 15_000 }
  );
});
