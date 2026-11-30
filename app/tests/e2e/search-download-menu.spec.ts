import { test, expect } from "./fixtures";

// afs5jm: on /search the Download menu keeps All columns first (CSV, Excel, as today); a preset
// downloads at once in the format picked, with no dialog; Customize columns… opens a dialog of column
// groups that starts from the last choice.
const SEARCH = "/search?unit_type=legal_unit&physical_region_path=46.29";

// Chromium asks where to save first (showSaveFilePicker), which waits for a person; without it the
// export writes in the browser and saves at the end, as in Firefox.
test.beforeEach(async ({ signedIn: page }) => {
  await page.addInitScript(() => {
    delete (window as unknown as { showSaveFilePicker?: unknown }).showSaveFilePicker;
  });
});

test("a preset downloads at once with its columns; Customize starts from the last choice", async ({ signedIn: page }) => {
  await page.goto(SEARCH);
  const menu = page.getByRole("button", { name: "Download" });

  await menu.click();
  const preset = page.locator('[data-export-preset="identification"]');
  await preset.focus();
  await page.keyboard.press("ArrowRight");
  const presetRequest = page.waitForRequest((r) => r.url().includes("/api/search/export"));
  const presetSaved = page.waitForEvent("download");
  // The preset's submenu, which opens beside the menu: its CSV.
  await page.locator('[data-slot="dropdown-menu-sub-content"]').getByRole("menuitem", { name: "CSV" }).click();
  const presetUrl = new URL((await presetRequest).url());
  expect(presetUrl.searchParams.get("columns")?.split(",")).toEqual(
    expect.arrayContaining(["tax_ident", "name", "valid_from", "valid_to"])
  );
  await expect(page.locator("[data-export-columns-dialog]")).toHaveCount(0);
  // The file is saved: the download ran to its end.
  expect((await presetSaved).suggestedFilename()).toBe("legal_units.csv");
  await expect(menu).toBeVisible({ timeout: 30_000 });
  await expect(page.locator("[data-download-menu]")).toHaveCount(0);

  await expect(async () => {
    await menu.click();
    await expect(page.locator("[data-export-customize]")).toBeVisible({ timeout: 2_000 });
  }).toPass({ timeout: 20_000 });
  await page.locator("[data-export-customize]").click();
  const dialog = page.locator("[data-export-columns-dialog]");
  await expect(dialog).toBeVisible();
  await dialog.locator("[data-export-columns-none]").click();
  await dialog.locator('[data-export-column-group="identifiers"]').click();
  await dialog.locator('[data-export-column-group="contact"]').click();
  const customRequest = page.waitForRequest((r) => r.url().includes("/api/search/export"));
  const customSaved = page.waitForEvent("download");
  await dialog.locator("[data-export-columns-csv]").click();
  const customUrl = new URL((await customRequest).url());
  expect(customUrl.searchParams.get("columns")).toBe(
    "tax_ident,web_address,email_address,phone_number,landline,mobile_number,fax_number"
  );
  await customSaved;
  await expect(menu).toBeVisible({ timeout: 30_000 });

  // The dialog opens again on the last choice, also after a reload (this browser's local storage).
  await page.reload();
  await expect(menu).toBeVisible({ timeout: 30_000 });
  await menu.click();
  await expect(page.locator("[data-export-customize]")).toBeVisible();
  await page.locator("[data-export-customize]").click();
  await expect(dialog.locator('[data-export-column-group="identifiers"]')).toHaveAttribute("data-state", "checked");
  await expect(dialog.locator('[data-export-column-group="contact"]')).toHaveAttribute("data-state", "checked");
  await expect(dialog.locator('[data-export-column-group="activity"]')).toHaveAttribute("data-state", "unchecked");
});

test("All columns downloads today's file: no columns= in the request", async ({ signedIn: page }) => {
  await page.goto(SEARCH);
  await page.getByRole("button", { name: "Download" }).click();
  const request = page.waitForRequest((r) => r.url().includes("/api/search/export"));
  const saved = page.waitForEvent("download");
  await page.getByRole("menuitem", { name: "CSV" }).first().click();
  expect(new URL((await request).url()).searchParams.has("columns")).toBe(false);
  await saved;
});
