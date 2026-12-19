import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startImportJob, LEGAL_UNITS } from "./fixtures";

// q1xhg4: a job in review offers "Approve OK rows" and "Approve OK and warning rows" beside
// Reject, each with the number of rows it processes. Approved for its OK rows, the row with a
// warning is held back (action hold, state analysed, no error, its warning kept: yzga6e), the job records who chose which,
// and the data page shows the held-back row under its own filter with a download.
test("review approves OK rows only and holds back the warning row", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(300_000);
  const job = await startImportJob(
    page,
    `q1xhg4 approve ok rows ${e2eMarker}`,
    LEGAL_UNITS
  );
  const n = Date.now() % 1_000_000;
  const file = join(mkdtempSync(join(tmpdir(), "q1xhg4-")), "units.csv");
  writeFileSync(
    file,
    "tax_ident,name,physical_address_part1,physical_postcode,physical_country_iso_2,physical_region_code,birth_date\n" +
      `q1x${n}a,OK ${e2eMarker},Storgata 1,0155,NO,0301,\n` +
      `q1x${n}b,Warning ${e2eMarker},Storgata 2,0155,NO,,\n` +
      `,Error ${e2eMarker},Storgata 3,0155,NO,0301,\n`
  );
  await page.locator("#file-upload").setInputFiles(file);
  const upload = page.waitForResponse((r) =>
    r.url().includes("/api/import/upload")
  );
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);

  await expect(async () => {
    const [j] = await rest<{ state: string }[]>(
      page,
      `import_job?select=state&id=eq.${job.id}`
    );
    expect(j.state).toBe("waiting_for_review");
  }).toPass({ timeout: 240_000, intervals: [2000] });

  // The job list offers both approvals with their counts.
  await page.goto("/import/jobs");
  const listRow = page.locator("tbody tr").filter({
    has: page.getByRole("cell", { name: String(job.id), exact: true }),
  });
  // A press before the page has hydrated opens nothing; it is repeated until the menu shows.
  // The list refreshes as jobs change, which can close an open menu; the menu is opened and read in
  // one attempt (run 50439105668 saw it open, then gone before its text was read).
  await expect(async () => {
    await listRow.getByRole("button", { name: "Open menu" }).click();
    await expect(page.locator('[data-approve-rows="ok"]')).toHaveText(
      "Approve OK rows (1)",
      { timeout: 2000 }
    );
    await expect(
      page.locator('[data-approve-rows="ok_and_warning"]')
    ).toHaveText("Approve OK and warning rows (2)", { timeout: 2000 });
  }).toPass({ timeout: 30_000 });
  await page.keyboard.press("Escape");

  // The data page offers the same, beside Reject; approve the OK rows there.
  await page.goto(`/import/jobs/${job.slug}/data`);
  const approveOk = page.getByRole("button", { name: "Approve OK rows (1)" });
  await expect(approveOk).toBeVisible();
  await expect(
    page.getByRole("button", { name: "Approve OK and warning rows (2)" })
  ).toBeVisible();
  await expect(page.getByRole("button", { name: "Reject" })).toBeVisible();
  await approveOk.click();

  await expect(async () => {
    const [j] = await rest<{ state: string }[]>(
      page,
      `import_job?select=state&id=eq.${job.id}`
    );
    expect(j.state).toBe("finished");
  }).toPass({ timeout: 240_000, intervals: [2000] });

  const [done] = await rest<
    {
      approved_rows: string;
      approved_by: { email: string };
      imported_rows: number;
      held_back_warning_row_count: number;
      data_table_name: string;
    }[]
  >(
    page,
    `import_job?select=approved_rows,approved_by:user!approved_by_user_id(email),imported_rows,held_back_warning_row_count,data_table_name&id=eq.${job.id}`
  );
  expect(done).toMatchObject({
    approved_rows: "ok",
    approved_by: {
      email: process.env.E2E_EMAIL ?? "e2e.admin@statbus.org",
    },
    imported_rows: 1,
    held_back_warning_row_count: 1,
  });
  const rows = await rest<
    { name_raw: string; state: string; action: string; warnings: unknown }[]
  >(
    page,
    `${done.data_table_name}?select=name_raw,state,action,warnings&order=row_id`
  );
  expect(
    rows.map((r) => [r.name_raw.split(" ")[0], r.state, r.action])
  ).toEqual([
    ["OK", "processed", "use"],
    ["Warning", "analysed", "hold"],
    ["Error", "error", "skip"],
  ]);
  expect(rows[1].warnings).not.toBeNull();

  // The held-back row shows under its filter, with its warning, and can be downloaded.
  await page.reload();
  const heldBack = page.locator("[data-held-back-filter]");
  await expect(heldBack).toHaveText(/1\s*held back/);
  await heldBack.click();
  const shown = page.locator("tbody tr");
  await expect(shown).toHaveCount(1);
  await expect(shown).toContainText(`Warning ${e2eMarker}`);
  await expect(shown).toContainText(/missing/i);

  const download = await page.request.get(
    `/api/import/download?slug=${job.slug}&filter=held_back&format=csv`
  );
  expect(download.ok()).toBeTruthy();
  const csv = await download.text();
  expect(csv).toContain(`Warning ${e2eMarker}`);
  expect(csv).not.toContain(`OK ${e2eMarker}`);
  expect(csv).not.toContain(`Error ${e2eMarker}`);
});
