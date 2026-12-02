import { test, expect, rest, startImportJob } from "./fixtures";
import type { Page } from "@playwright/test";

// cpmwx2 (owner 2026-12-01 22:26): from a job's data page the palette clones the job in one of two
// ways, named by what they copy. "Clone settings…" makes a job with every setting of its source and
// opens its upload page; "Clone settings and upload…" also copies the source's uploaded rows and
// opens the new job's data page. Both ask for the new job's review mode. A clone keeps its source's
// edit comment (the test's marker), so the fixture deletes source and clones after the test.
type Job = {
  id: number;
  slug: string;
  description: string | null;
  note: string | null;
  default_data_source_code: string | null;
  edit_comment: string | null;
  review: string;
  empty_cells: string;
  upload_table_name: string;
};
const JOB_COLUMNS = "id,slug,description,note,default_data_source_code,edit_comment,review,empty_cells,upload_table_name";

/** A source job made through the import page, its file uploaded through the upload page, then
 *  given the settings a clone must carry. */
async function sourceJob(page: Page, e2eMarker: string) {
  const { id } = await startImportJob(page, e2eMarker);
  await page.locator('input[type="file"]').setInputFiles({
    name: "shops.csv",
    mimeType: "text/csv",
    buffer: Buffer.from(
      "tax_ident,legal_unit_tax_ident,name,valid_from,valid_to\n" +
        "900000041,900000040,Shop A,2026-01-01,infinity\n" +
        "900000042,900000040,Shop B,2026-01-01,infinity\n",
      "utf-8"
    ),
  });
  await page.getByRole("button", { name: /^Upload/ }).click();
  await expect
    .poll(async () => (await rest<{ state: string }[]>(page, `import_job?select=state&id=eq.${id}`))[0]?.state, {
      timeout: 60_000,
    })
    .not.toBe("waiting_for_upload");
  const updated = await page.request.patch(`/rest/import_job?id=eq.${id}`, {
    data: { description: `Clone source ${e2eMarker}`, note: "A note to carry", default_data_source_code: "brreg", review: "never" },
  });
  expect(updated.ok()).toBeTruthy();
  const [source] = await rest<Job[]>(page, `import_job?select=${JOB_COLUMNS}&id=eq.${id}`);
  return source;
}

/** Clones the source from its data page. The review step opens on the source's own review mode
 *  (never, the last option), so Enter alone keeps it; a review mode given is picked instead. */
async function cloneFromPalette(page: Page, source: Job, option: RegExp, review?: string) {
  await page.goto(`/import/jobs/${source.slug}/data`);
  await page.getByRole("button", { name: "Menu" }).click();
  await page.getByRole("option", { name: option }).click();
  await expect(page.getByRole("option", { selected: true })).toHaveText(/^Never review/);
  if (review) await page.getByRole("option", { name: review }).click();
  else await page.keyboard.press("Enter");
}

/** The slug of the job a page for another job than the source shows: the clone's. */
async function cloneSlug(page: Page, source: Job, path: RegExp) {
  await page.waitForURL((url) => path.test(url.pathname) && !url.pathname.includes(`/${source.slug}`));
  return page.url().match(/import_job_\d+/)![0];
}

function expectSettingsOf(clone: Job, source: Job) {
  expect(clone.id).not.toBe(source.id);
  expect(clone).toMatchObject({
    description: `Clone of job #${source.id}: ${source.description}`,
    note: "A note to carry",
    default_data_source_code: "brreg",
    edit_comment: source.edit_comment,
    empty_cells: source.empty_cells,
  });
}

test("Clone settings makes a job with every setting of its source and opens its upload page", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const source = await sourceJob(page, e2eMarker);
  await cloneFromPalette(page, source, /^Clone settings…/);
  const slug = await cloneSlug(page, source, /\/upload\/import_job_\d+/);
  const [clone] = await rest<(Job & { state: string })[]>(page, `import_job?select=${JOB_COLUMNS},state&slug=eq.${slug}`);
  expectSettingsOf(clone, source);
  expect(clone.review).toBe("never");
  // No rows: a job's upload table marks the upload complete when its first rows arrive.
  expect(clone.state).toBe("waiting_for_upload");
});

test("Clone settings and upload also copies the source's rows and opens the new job's data page", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const source = await sourceJob(page, e2eMarker);
  await cloneFromPalette(page, source, /^Clone settings and upload…/, "Always review");
  // While it copies, the palette says so; the new job's page then shows its rows or what it waits
  // for, never an error that its table is not loaded yet.
  // The toast's title is also read out by its live region, so the text is on the page twice.
  await expect(page.getByText(`Cloning job ${source.id}…`).first()).toBeVisible();
  const slug = await cloneSlug(page, source, /\/import\/jobs\/import_job_\d+\/data/);
  await expect(page.locator("[data-import-data-not-ready], table").first()).toBeVisible({ timeout: 30_000 });
  await expect(page.getByText(/Failed to load table data/)).toHaveCount(0);
  const [clone] = await rest<Job[]>(page, `import_job?select=${JOB_COLUMNS}&slug=eq.${slug}`);
  expectSettingsOf(clone, source);
  expect(clone.review).toBe("always");
  // The REST API serves a new job's upload table once it has reloaded its schema.
  await expect
    .poll(async () => {
      const response = await page.request.get(`/rest/${clone.upload_table_name}?select=name&order=row_id`);
      return response.ok() ? ((await response.json()) as { name: string }[]).map((r) => r.name) : response.status();
    }, { timeout: 30_000 })
    .toEqual(["Shop A", "Shop B"]);
});
