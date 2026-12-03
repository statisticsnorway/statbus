import { test, expect } from "./fixtures";
import type { Page } from "@playwright/test";

// p407df: the column settings box stays open while columns and profiles are toggled, each toggle
// shows in the table behind it, and Esc, a click outside or Done closes it.

const box = (page: Page) => page.locator("[data-column-settings-box]");
const headerCells = (page: Page) => page.locator("thead th");

async function openBox(page: Page) {
  await page.locator("[data-column-settings]").click();
  await expect(box(page)).toBeVisible();
}

test("the column settings box stays open while toggling and closes on Esc, outside click and Done", async ({
  signedIn: page,
}) => {
  await page.goto("/search");
  await expect(page.locator("tbody tr").first()).toBeVisible();
  await openBox(page);

  const toggles = box(page).locator(
    '[cmdk-group]:has([cmdk-group-heading]:text("Toggle Columns")) [cmdk-item]:not([data-disabled="true"])'
  );
  for (const i of [0, 1, 2]) {
    const before = await headerCells(page).count();
    await toggles.nth(i).click();
    await expect(headerCells(page)).not.toHaveCount(before);
    await expect(box(page)).toBeVisible();
  }

  for (const profile of ["Brief", "All", "Regular"]) {
    await box(page).locator(`[cmdk-item][data-value="${profile}"]`).click();
    await expect(box(page)).toBeVisible();
  }
  await page.screenshot({
    path: `../tmp/p407df-open-${test.info().project.name}.png`,
  });

  await page.keyboard.press("Escape");
  await expect(box(page)).toBeHidden();

  await openBox(page);
  await page.mouse.click(5, 5);
  await expect(box(page)).toBeHidden();

  await openBox(page);
  await box(page).getByRole("button", { name: "Done" }).click();
  await expect(box(page)).toBeHidden();
});
