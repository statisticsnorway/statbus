import { test, expect } from "./fixtures";

// b2wwd3 (Hedda 2026-11-29 19:36, owner 23:54): on an ordinary laptop screen the Search map and its
// side panel were squeezed under the title and filters. The map row is the window's height less the
// top bar; the title and filters above it scroll away.
for (const [width, height] of [
  [1366, 768],
  [1440, 900],
  [1920, 1080],
]) {
  test(`at ${width}x${height} the map row is the window's height less the top bar`, async ({ signedIn: page }) => {
    await page.setViewportSize({ width, height });
    await page.goto("/search/map");
    const row = page.locator("[data-regions-map-row]");
    await expect(row).toBeVisible();
    // The signed-in bar (with the time frame button), not its loading skeleton.
    await expect(page.locator("[data-top-bar] [data-time-frame-ident]")).toBeVisible();
    const topBar = await page.locator("[data-top-bar]").evaluate((h) => h.getBoundingClientRect().height);
    await expect
      .poll(() => row.evaluate((r) => Math.round(r.getBoundingClientRect().height)))
      .toBe(Math.round(height - topBar));
  });
}
