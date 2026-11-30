import { test, expect } from "./fixtures";

// b2wwd3 (Hedda 2026-11-29 19:36, owner 23:54): on an ordinary laptop screen the Search map and its
// side panel were squeezed under the title and filters. The map row is the window's height less the
// top bar; the title and filters above it scroll away.
for (const [width, height] of [
  [1366, 768],
  [1440, 900],
  [1920, 1080],
]) {
  test(`at ${width}x${height} the map row is the window's height less the top bar`, async ({
    signedIn: page,
  }) => {
    await page.setViewportSize({ width, height });
    await page.goto("/search/map");
    const row = page.locator("[data-regions-map-row]");
    await expect(row).toBeVisible();
    // The signed-in bar (with the time frame button), not its loading skeleton.
    await expect(
      page.locator("[data-top-bar] [data-time-frame-ident]")
    ).toBeVisible();
    const topBar = await page
      .locator("[data-top-bar]")
      .evaluate((h) => h.getBoundingClientRect().height);
    await expect
      .poll(() =>
        row.evaluate((r) => Math.round(r.getBoundingClientRect().height))
      )
      .toBe(Math.round(height - topBar));
  });
}

// b2wwd3 (owner 2026-11-30 00:10): in a page that scrolls, a plain wheel over the map scrolls the
// page, so the map does not trap the reader; Ctrl (⌘ on a Mac) with the wheel zooms the map.
test("over the map a plain wheel scrolls the page and Ctrl with the wheel zooms the map", async ({
  signedIn: page,
}) => {
  await page.setViewportSize({ width: 1366, height: 768 });
  await page.goto("/search/map");
  await expect(
    page.locator("[data-top-bar] [data-time-frame-ident]")
  ).toBeVisible();
  const canvas = page.locator("[data-regions-map-row] canvas");
  await expect(canvas).toBeVisible();
  const map = () =>
    page.evaluate(
      () =>
        (
          window as unknown as { __statbusMap?: { getZoom(): number } }
        ).__statbusMap?.getZoom() ?? null
    );
  // The map opens at a start view and then fits its regions; read its zoom once that has settled.
  const settled = () =>
    page.evaluate(() => {
      const m = (
        window as unknown as {
          __statbusMap?: { loaded(): boolean; isMoving(): boolean };
        }
      ).__statbusMap;
      return !!m && m.loaded() && !m.isMoving();
    });
  await expect.poll(settled, { timeout: 30_000 }).toBe(true);
  await page.waitForTimeout(1000);
  await expect.poll(settled).toBe(true);
  const zoomBefore = await map();
  const box = (await canvas.boundingBox())!;
  await page.mouse.move(box.x + box.width / 2, box.y + 60);
  await page.mouse.click(box.x + box.width / 2, box.y + 60);

  await page.mouse.wheel(0, 200);
  await expect
    .poll(() => page.evaluate(() => Math.round(scrollY)))
    .toBeGreaterThan(0);
  expect(await map()).toBe(zoomBefore);

  const scrolled = await page.evaluate(() => scrollY);
  await page.keyboard.down("Control");
  await page.mouse.wheel(0, -300);
  await page.keyboard.up("Control");
  await expect.poll(map).toBeGreaterThan(zoomBefore!);
  expect(await page.evaluate(() => scrollY)).toBe(scrolled);
});

// b2wwd3 (owner 2026-11-30 05:29-05:31): the + and − buttons zoom about the highlighted region, so
// it stays where it is on the screen while the map grows around it. Norway, the installation's own
// country, has the empty path, and is picked as any other (owner 06:36).
for (const country of ["Sweden", "Norway"]) {
  test(`the + button zooms about the picked region, ${country}, which stays where it is on the screen`, async ({
    signedIn: page,
  }) => {
    await page.setViewportSize({ width: 1366, height: 768 });
    await page.goto("/search/map");
    await expect(
      page.locator("[data-top-bar] [data-time-frame-ident]")
    ).toBeVisible();
    type M = {
      loaded(): boolean;
      isMoving(): boolean;
      getZoom(): number;
      project(p: [number, number]): { x: number; y: number };
    };
    const settled = () =>
      page.evaluate(() => {
        const m = (window as unknown as { __statbusMap?: M }).__statbusMap;
        return !!m && m.loaded() && !m.isMoving();
      });
    await expect.poll(settled, { timeout: 30_000 }).toBe(true);
    await page.waitForTimeout(1000);
    // Pick the country in the list with its eye, as a reader would.
    const row = page
      .locator("[data-child-row]")
      .filter({ hasText: country })
      .first();
    await row.locator("[data-child-show]").click();
    await expect(row).toHaveClass(/bg-gray-100/);
    await expect.poll(settled).toBe(true);
    const [lng, lat] = await page.evaluate(() => {
      const m = (
        window as unknown as {
          __statbusMap?: {
            querySourceFeatures(
              id: string
            ): { geometry: { coordinates: number[] } }[];
          };
        }
      ).__statbusMap!;
      const f = m.querySourceFeatures("picked-region")[0];
      return f ? f.geometry.coordinates : [NaN, NaN];
    });
    expect(Number.isFinite(lng)).toBe(true);
    const at = () =>
      page.evaluate(
        ([x, y]) =>
          (window as unknown as { __statbusMap?: M }).__statbusMap!.project([
            x,
            y,
          ]),
        [lng, lat]
      );
    const before = await at();
    const zoomBefore = await page.evaluate(() =>
      (window as unknown as { __statbusMap?: M }).__statbusMap!.getZoom()
    );
    await page.locator(".maplibregl-ctrl-zoom-in").click();
    await expect.poll(settled).toBe(true);
    await expect
      .poll(() =>
        page.evaluate(() =>
          (window as unknown as { __statbusMap?: M }).__statbusMap!.getZoom()
        )
      )
      .toBeCloseTo(zoomBefore + 1, 1);
    const after = await at();
    expect(Math.abs(after.x - before.x)).toBeLessThan(2);
    expect(Math.abs(after.y - before.y)).toBeLessThan(2);
  });
}

// b2wwd3: a unit's map expanded to the full screen has nothing else to scroll, so there the plain
// wheel zooms the map.
test("the unit map expanded to the full screen zooms with a plain wheel", async ({
  signedIn: page,
}) => {
  const [unit] = await (
    await page.request.get(
      "/rest/statistical_unit?unit_type=eq.enterprise&physical_region_path=cd.03&select=unit_id&limit=1"
    )
  ).json();
  await page.goto(`/enterprises/${unit.unit_id}/map`);
  await page.locator("[data-units-map-expand]").click();
  await expect(page.locator("[data-units-map][data-expanded]")).toBeVisible();
  const map = () =>
    page.evaluate(
      () =>
        (
          window as unknown as { __statbusMap?: { getZoom(): number } }
        ).__statbusMap?.getZoom() ?? null
    );
  const settled = () =>
    page.evaluate(() => {
      const m = (
        window as unknown as {
          __statbusMap?: { loaded(): boolean; isMoving(): boolean };
        }
      ).__statbusMap;
      return !!m && m.loaded() && !m.isMoving();
    });
  await expect.poll(settled, { timeout: 30_000 }).toBe(true);
  await page.waitForTimeout(1000);
  const zoomBefore = await map();
  const box = (await page.locator("[data-units-map] canvas").boundingBox())!;
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.wheel(0, 300);
  await expect.poll(map).toBeLessThan(zoomBefore!);
});

// b2wwd3: Expand pressed while the map library still loads (a busy machine) gives the expanded map
// its plain-wheel zoom too: the map is made with the setting of the moment it is made.
test("the unit map expanded before the map has loaded still zooms with a plain wheel", async ({
  signedIn: page,
}) => {
  await page.route("**/*maplibre*", async (route) => {
    await new Promise((resolve) => setTimeout(resolve, 4000));
    await route.continue();
  });
  const [unit] = await (
    await page.request.get(
      "/rest/statistical_unit?unit_type=eq.enterprise&physical_region_path=cd.03&select=unit_id&limit=1"
    )
  ).json();
  await page.goto(`/enterprises/${unit.unit_id}/map`);
  await page.locator("[data-units-map-expand]").click();
  await expect(page.locator("[data-units-map][data-expanded]")).toBeVisible();
  const gesturesShared = () =>
    page.evaluate(
      () =>
        (
          window as unknown as {
            __statbusMap?: { cooperativeGestures: { isEnabled(): boolean } };
          }
        ).__statbusMap?.cooperativeGestures.isEnabled() ?? null
    );
  await expect.poll(gesturesShared, { timeout: 30_000 }).not.toBeNull();
  expect(await gesturesShared()).toBe(false);
});
