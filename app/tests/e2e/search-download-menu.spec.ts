import type { Page } from "@playwright/test";
import { test, expect, rest, regionWithUnits } from "./fixtures";

// afs5jm: on /search the Download menu's first line states the rows and which columns the file has
// ("3 rows · All columns"), and opens the choice of them: All columns (the default), the five
// presets, Customize columns…. Choosing sets the columns; CSV or Excel below downloads them. The
// choice is kept in this browser. Customize returns to the menu when it closes.
/** The legal units of the instance's smallest region holding some keep the files small. */
const search = async (page: Page) =>
  `/search?unit_type=legal_unit&physical_region_path=${await regionWithUnits(page, "legal_unit")}`;

/** How many legal units that search lists, read from the database as the same user. */
async function legalUnitsIn(page: Page, region: string) {
  const rows = await rest<unknown[]>(
    page,
    `statistical_unit?unit_type=eq.legal_unit&physical_region_path=cd.${region}&select=unit_id`
  );
  return rows.length;
}

// Chromium asks where to save first (showSaveFilePicker), which waits for a person; without it the
// export writes in the browser and saves at the end, as in Firefox.
test.beforeEach(async ({ signedIn: page }) => {
  await page.addInitScript(() => {
    delete (window as unknown as { showSaveFilePicker?: unknown }).showSaveFilePicker;
  });
});

/** Opens the first line's submenu of column choices, as a keyboard user does. */
async function openColumnChoice(page: Page) {
  const line = page.locator("[data-export-columns-choice]");
  await line.focus();
  await page.keyboard.press("ArrowRight");
  await expect(page.locator('[data-slot="dropdown-menu-sub-content"]')).toBeVisible();
}

/** Downloads CSV from the open menu; returns the request's columns= (null for every column). */
async function downloadCsv(page: Page): Promise<string | null> {
  const request = page.waitForRequest((r) => r.url().includes("/api/search/export"));
  const saved = page.waitForEvent("download");
  await page.locator("[data-download-menu]").getByRole("menuitem", { name: "CSV", exact: true }).click();
  const columns = new URL((await request).url()).searchParams.get("columns");
  await saved;
  return columns;
}

test("the first line chooses the columns, CSV downloads them, and the choice is kept", async ({ signedIn: page }) => {
  const region = await regionWithUnits(page, "legal_unit");
  const count = await legalUnitsIn(page, region);
  await page.goto(`/search?unit_type=legal_unit&physical_region_path=${region}`);
  const menu = page.getByRole("button", { name: "Download" });
  const line = page.locator("[data-export-columns-choice]");

  await menu.click();
  await expect(line).toHaveText(new RegExp(`^${count} rows · All columns`));
  expect(await downloadCsv(page)).toBeNull();

  await expect(menu).toBeVisible({ timeout: 30_000 });
  await menu.click();
  await openColumnChoice(page);
  await page.locator('[data-export-preset="identification"]').click();
  // Choosing does not download: the line names the choice and the menu stays for the format.
  await expect(line).toHaveText(/· Identification/);
  expect((await downloadCsv(page))?.split(",")).toEqual(
    expect.arrayContaining(["tax_ident", "name", "valid_from", "valid_to"])
  );

  await page.reload();
  await expect(menu).toBeVisible({ timeout: 30_000 });
  await menu.click();
  await expect(line).toHaveText(/· Identification/);
});

test("Customize sets custom columns, starts from the last choice, and returns to the menu", async ({ signedIn: page }) => {
  await page.goto(await search(page));
  const menu = page.getByRole("button", { name: "Download" });
  const line = page.locator("[data-export-columns-choice]");
  const dialog = page.locator("[data-export-columns-dialog]");

  await menu.click();
  await openColumnChoice(page);
  await page.locator("[data-export-customize]").click();
  await expect(dialog).toBeVisible();
  await dialog.locator("[data-export-columns-none]").click();
  await dialog.locator('[data-export-column-group="identifiers"]').click();
  await dialog.locator('[data-export-column-group="contact"]').click();
  await dialog.locator("[data-export-columns-apply]").click();

  // Back in the menu, which names the custom choice; CSV downloads those columns.
  await expect(line).toHaveText(/· Custom columns/);
  // The identifiers group is the instance's enabled identifier types, in their order.
  const idents = await rest<{ code: string }[]>(page, "external_ident_type_enabled?select=code&order=priority,code");
  expect(await downloadCsv(page)).toBe(
    [...idents.map((r) => r.code), "web_address,email_address,phone_number,landline,mobile_number,fax_number"].join(",")
  );

  await page.reload();
  await expect(menu).toBeVisible({ timeout: 30_000 });
  await menu.click();
  await openColumnChoice(page);
  await page.locator("[data-export-customize]").click();
  await expect(dialog.locator('[data-export-column-group="identifiers"]')).toHaveAttribute("data-state", "checked");
  await expect(dialog.locator('[data-export-column-group="contact"]')).toHaveAttribute("data-state", "checked");
  await expect(dialog.locator('[data-export-column-group="activity"]')).toHaveAttribute("data-state", "unchecked");
});
