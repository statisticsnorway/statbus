import { test, expect } from "./fixtures";

// 5necw2 (owner 2026-12-17): /regions is simple, code, name and level, until the switch Advanced
// is on, as on Upload regions; then it shows each region's kind, what the kinds mean, and the
// coordinates with their filter.
test("Advanced on /regions adds the kind and the coordinates", async ({
  signedIn: page,
}) => {
  await page.goto("/regions");
  // The switch starts from the stored regions once they load; set it after that, or it flips back.
  await page.waitForLoadState("networkidle");
  const advanced = page.getByRole("switch", { name: "Advanced" });
  await expect(advanced).toBeVisible();
  const header = page.locator("thead");

  if ((await advanced.getAttribute("data-state")) === "checked")
    await advanced.click();
  await expect(advanced).toHaveAttribute("data-state", "unchecked");
  await expect(header).toContainText("Code");
  await expect(header).toContainText("Level");
  await expect(header).not.toContainText("Kind");
  await expect(header).not.toContainText("Coordinates");
  await expect(page.locator("[data-region-kinds-explained]")).toHaveCount(0);
  await expect(page.locator("[data-regions-coordinates-filter]")).toHaveCount(
    0
  );

  await advanced.click();
  await expect(advanced).toHaveAttribute("data-state", "checked");
  await expect(header).toContainText("Kind");
  await expect(header).toContainText("Coordinates");
  await expect(page.locator("[data-region-kinds-explained]")).toBeVisible();
  await expect(page.locator("[data-regions-coordinates-filter]")).toBeVisible();
});
