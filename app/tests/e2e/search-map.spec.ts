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

// b2wwd3 (owner 2026-11-30 05:29-06:58): a region picked with its eye stays picked through a click
// on empty map, and + and − bring it to the centre as they zoom. Norway, the installation's own
// country, has the empty path, and is picked as any other (owner 06:36).
for (const country of ["Sweden", "Norway"]) {
  test(`a click on empty map keeps the picked region, ${country}, and + pans it to the middle of the map in view`, async ({
    signedIn: page,
  }) => {
    // The owner's window (2026-11-30 18:17), the page at its top.
    await page.setViewportSize({ width: 1445, height: 897 });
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
    const zoomBefore = await page.evaluate(() =>
      (window as unknown as { __statbusMap?: M }).__statbusMap!.getZoom()
    );
    // A click on empty map (the sea west of Africa) keeps the pick (owner 2026-11-30 06:58).
    const canvas = (await page
      .locator("[data-regions-map-row] canvas")
      .boundingBox())!;
    await page.mouse.click(canvas.x + 150, canvas.y + canvas.height - 150);
    await expect(row).toHaveClass(/bg-gray-100/);
    // + zooms one step and brings the picked country to the map's centre (owner 06:58).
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
    // The middle of the part of the map in the window (owner 2026-11-30 18:17): the page is at the
    // top, so the map runs past the window's bottom and its own centre is lower than that middle.
    const seen = await page
      .locator("[data-regions-map-row] canvas")
      .evaluate((c) => {
        const b = c.getBoundingClientRect();
        const top = Math.max(b.top, 0);
        const bottom = Math.min(b.bottom, innerHeight);
        return {
          x: b.width / 2,
          y: (top + bottom) / 2 - b.top,
          clipped: b.bottom > innerHeight,
        };
      });
    expect(seen.clipped).toBe(true);
    expect(Math.abs(after.x - seen.x)).toBeLessThan(2);
    expect(Math.abs(after.y - seen.y)).toBeLessThan(2);
  });
}

// b2wwd3 (owner 2026-11-30 20:58): with Canada's eye on, + pressed several times quickly zoomed into
// West Africa, about the map's starting centre. Each press must zoom in on the selected country.
test("with Canada picked by its eye, + pressed five times quickly zooms in on Canada", async ({
  signedIn: page,
}) => {
  await page.setViewportSize({ width: 1445, height: 897 });
  await page.goto("/search/map");
  await expect(
    page.locator("[data-top-bar] [data-time-frame-ident]")
  ).toBeVisible();
  type M = {
    loaded(): boolean;
    isMoving(): boolean;
    getZoom(): number;
    getCenter(): { lng: number; lat: number };
  };
  const map = () =>
    page.evaluate(() => {
      const m = (window as unknown as { __statbusMap?: M }).__statbusMap;
      return m
        ? {
            ready: m.loaded() && !m.isMoving(),
            zoom: m.getZoom(),
            lng: m.getCenter().lng,
            lat: m.getCenter().lat,
          }
        : null;
    });
  await expect
    .poll(async () => (await map())?.ready, { timeout: 30_000 })
    .toBe(true);
  await page.waitForTimeout(1000);
  const start = (await map())!;
  const eye = page.locator('[data-child-row="country:CA"] [data-child-show]');
  await eye.click();
  await expect(eye).toHaveAttribute("aria-pressed", "true");
  const plus = page.locator("[data-regions-map-row] .maplibregl-ctrl-zoom-in");
  for (let i = 0; i < 5; i++) {
    await plus.click();
    await page.waitForTimeout(150);
  }
  await expect.poll(async () => (await map())?.ready).toBe(true);
  const end = (await map())!;
  // One step a press, and the map over Canada (its centre at about 106° W, 56° N).
  expect(end.zoom).toBeCloseTo(start.zoom + 5, 0);
  expect(end.lng).toBeLessThan(-80);
  expect(end.lat).toBeGreaterThan(40);
});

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

// b2wwd3 (owner 2026-12-01 09:58): he picks a country with its eye, clicks the map to focus it and
// presses the + key. The key zooms in on the selected country as the + button does.
test("with Lithuania picked by its eye, the + key on the focused map zooms in on Lithuania", async ({
  signedIn: page,
}) => {
  await page.setViewportSize({ width: 1445, height: 897 });
  await page.goto("/search/map");
  await expect(
    page.locator("[data-top-bar] [data-time-frame-ident]")
  ).toBeVisible();
  type M = {
    loaded(): boolean;
    isMoving(): boolean;
    getZoom(): number;
    getCenter(): { lng: number; lat: number };
  };
  const map = () =>
    page.evaluate(() => {
      const m = (window as unknown as { __statbusMap?: M }).__statbusMap;
      return m
        ? {
            ready: m.loaded() && !m.isMoving(),
            zoom: m.getZoom(),
            lng: m.getCenter().lng,
            lat: m.getCenter().lat,
          }
        : null;
    });
  await expect
    .poll(async () => (await map())?.ready, { timeout: 30_000 })
    .toBe(true);
  await page.waitForTimeout(1000);
  const start = (await map())!;
  const eye = page.locator('[data-child-row="country:LT"] [data-child-show]');
  await eye.click();
  await expect(eye).toHaveAttribute("aria-pressed", "true");
  // Focus the map with a click on empty sea (the South Atlantic), not on a region.
  const canvas = (await page
    .locator("[data-regions-map-row] canvas")
    .boundingBox())!;
  await page.mouse.click(canvas.x + 150, canvas.y + canvas.height - 120);
  await expect(eye).toHaveAttribute("aria-pressed", "true");
  for (let i = 0; i < 3; i++) {
    await page.keyboard.press("+");
    await page.waitForTimeout(400);
  }
  await expect.poll(async () => (await map())?.ready).toBe(true);
  const end = (await map())!;
  // Three steps, and the map over Lithuania (about 24° E, 55° N).
  expect(end.zoom).toBeCloseTo(start.zoom + 3, 0);
  expect(end.lng).toBeGreaterThan(15);
  expect(end.lat).toBeGreaterThan(45);
});

// b2wwd3 (owner 2026-12-01 10:12): 0 on the focused map shows everything, as the ⤢ button does.
test("the 0 key on the focused map shows everything, as the ⤢ button does", async ({
  signedIn: page,
}) => {
  await page.setViewportSize({ width: 1445, height: 897 });
  await page.goto("/search/map");
  await expect(
    page.locator("[data-top-bar] [data-time-frame-ident]")
  ).toBeVisible();
  type M = {
    loaded(): boolean;
    isMoving(): boolean;
    getZoom(): number;
    getCenter(): { lng: number; lat: number };
  };
  const view = () =>
    page.evaluate(() => {
      const m = (window as unknown as { __statbusMap?: M }).__statbusMap;
      return m && m.loaded() && !m.isMoving()
        ? {
            zoom: +m.getZoom().toFixed(2),
            lng: +m.getCenter().lng.toFixed(1),
            lat: +m.getCenter().lat.toFixed(1),
          }
        : null;
    });
  // The view once the map has stopped moving and loaded its tiles, which under a loaded machine
  // can take longer than any fixed wait.
  const settledView = async () => {
    let settled: Awaited<ReturnType<typeof view>> = null;
    await expect
      .poll(async () => (settled = await view()), { timeout: 30_000 })
      .not.toBeNull();
    return settled!;
  };
  await settledView();
  // The view ⤢ gives.
  await page.locator("[data-map-fit-all]").click();
  await page.waitForTimeout(1500);
  const fitted = await settledView();
  // Zoom in with the keys, then 0. The map runs past the window's bottom, so it is focused by a
  // click inside the window (on empty sea west of Africa).
  const canvas = (await page
    .locator("[data-regions-map-row] canvas")
    .boundingBox())!;
  await page.mouse.click(
    canvas.x + 150,
    Math.min(canvas.y + canvas.height, 897) - 120
  );
  await page.keyboard.press("+");
  await page.keyboard.press("+");
  await expect
    .poll(async () => (await view())?.zoom ?? 0, { timeout: 30_000 })
    .toBeGreaterThan(fitted.zoom + 1);
  await page.keyboard.press("0");
  await page.waitForTimeout(1500);
  await expect.poll(view).toEqual(fitted);
});
