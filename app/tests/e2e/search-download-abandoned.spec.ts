import { execSync } from "node:child_process";
import { test, expect, regionWithUnits } from "./fixtures";

// dc5693: a search download the browser leaves while the export is still opening (a reload just after
// Download) releases its database connection, as a completed, cut or closed-page download does.
// Reads pg_stat_activity through ./sb psql in the checkout the dev server runs from.
function openExports(): number {
  return Number(
    execSync(
      `cd .. && echo "SELECT count(*) FROM pg_stat_activity WHERE application_name='statbus-export'" | ./sb psql -At`
    )
      .toString()
      .trim()
  );
}

test("a download left while it opens releases its database connection", async ({ signedIn: page }) => {
  // Chromium would first ask where to save (showSaveFilePicker); without it the export starts at once.
  await page.addInitScript(() => {
    delete (window as unknown as { showSaveFilePicker?: unknown }).showSaveFilePicker;
  });
  await page.goto(`/search?unit_type=legal_unit&physical_region_path=${await regionWithUnits(page, "legal_unit")}`);
  expect(openExports()).toBe(0);

  await page.getByRole("button", { name: "Download" }).click();
  const request = page.waitForRequest((r) => r.url().includes("/api/search/export"));
  await page.getByRole("menuitem", { name: "CSV" }).first().click();
  await request;
  await page.reload();

  await expect.poll(openExports, { timeout: 10_000, intervals: [500] }).toBe(0);
});
