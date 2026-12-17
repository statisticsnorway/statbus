import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Page } from "@playwright/test";
import { test, expect, rest, startImportJob, LEGAL_UNITS } from "./fixtures";

// nzp2qd: while a job waits for review, Reject and Approve decide its fate, so the data page offers
// no Cancel import, and none shows after Reject. (A just approved job shows none either: the unit
// test of canCancelImportJob.) A rejected job says who rejected it and
// offers Clone. (A running job offers Cancel import: import-job-cancel.spec.ts.)

/** Uploads a file whose second row has a warning (no region), so the job stops for review. */
async function jobUnderReview(page: Page, comment: string, marker: string) {
  const job = await startImportJob(page, comment, LEGAL_UNITS);
  const n = Date.now() % 1_000_000;
  const file = join(mkdtempSync(join(tmpdir(), "nzp2qd-")), "units.csv");
  writeFileSync(
    file,
    "tax_ident,name,physical_address_part1,physical_postcode,physical_country_iso_2,physical_region_code\n" +
      `nzp${n}a,OK ${marker},Storgata 1,0155,NO,0301\n` +
      `nzp${n}b,Warning ${marker},Storgata 2,0155,NO,\n`
  );
  await page.locator("#file-upload").setInputFiles(file);
  const upload = page.waitForResponse((r) =>
    r.url().includes("/api/import/upload")
  );
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);
  await waitForState(page, job.id, "waiting_for_review");
  return job;
}

async function waitForState(page: Page, id: number, state: string) {
  await expect(async () => {
    const [j] = await rest<{ state: string }[]>(
      page,
      `import_job?select=state&id=eq.${id}`
    );
    expect(j.state).toBe(state);
  }).toPass({ timeout: 240_000, intervals: [1000] });
}

/** Records, from now on, whether a Cancel import button ever appears on the page. */
async function watchForCancel(page: Page) {
  await page.evaluate(() => {
    const w = window as unknown as { cancelSeen: boolean };
    w.cancelSeen = false;
    new MutationObserver(() => {
      if (document.querySelector("[data-job-cancel]")) w.cancelSeen = true;
    }).observe(document.body, { childList: true, subtree: true });
  });
}

async function cancelSeen(page: Page) {
  return page.evaluate(
    () => (window as unknown as { cancelSeen: boolean }).cancelSeen
  );
}

test("a job under review offers Reject and no Cancel import; rejected, it says who", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(300_000);
  const job = await jobUnderReview(page, `nzp2qd reject ${e2eMarker}`, e2eMarker);

  await page.goto(`/import/jobs/${job.slug}/data`);
  const reject = page.getByRole("button", { name: "Reject" });
  await expect(reject).toBeVisible();
  await expect(page.locator("[data-job-cancel]")).toHaveCount(0);

  await watchForCancel(page);
  await reject.click();
  await expect(page.locator("[data-job-rejected]")).toContainText(
    "Rejected by E2E Admin"
  );
  await expect(page.locator("[data-job-rejected] [data-job-clone]")).toBeVisible();
  expect(await cancelSeen(page)).toBe(false);
  await expect(page.locator("[data-job-cancel]")).toHaveCount(0);
});
