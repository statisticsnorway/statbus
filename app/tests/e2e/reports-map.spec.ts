import { test, expect, rest } from "./fixtures";

// ppvxg2 (Reports → Map, landed 2026-11-29) and 59va8w (Reports on a phone). Each test asserts what
// the page is defined to show, against the figures the database gives for the same filters.

type Facet = { stats: { count: number; stats_summary: Record<string, { sum?: number }> } };

/** The Map's own source for a region's figures, read as the same user. */
async function drilldownFigures(page: Parameters<typeof rest>[0], query: string): Promise<Facet["stats"]> {
  const answer = await rest<Facet>(page, `rpc/statistical_unit_facet_drilldown?${query}`);
  return answer.stats;
}

test("the selected region's row shows the drilldown's figures for the same filters", async ({ signedIn: page }) => {
  const drilldown = page.waitForRequest((r) => r.url().includes("/rest/rpc/statistical_unit_facet_drilldown"));
  await page.goto("/reports/map?unit_type=enterprise&physical_region_path=03&variable=count&shown=count,employees");
  const row = page.locator("[data-drilldown-map-selection]");
  await expect(row).toContainText("Oslo");
  // The row shows its name before its figures arrive ("…"); wait for the count to be a number.
  await expect(row.locator("td").nth(1)).toHaveText(/^[\d,]+$/);
  const cells = await row.locator("td").allInnerTexts();
  const shown = { count: Number(cells[1].replace(/,/g, "")), employees: Number(cells[2].replace(/,/g, "")) };
  const query = new URL((await drilldown).url()).search.slice(1);
  const stats = await drilldownFigures(page, query);
  expect(shown).toEqual({ count: stats.count, employees: Number(stats.stats_summary.employees?.sum ?? 0) });
});

test("with several measures shown each region's circle has a leg per measure", async ({ signedIn: page }) => {
  await page.goto("/reports/map?unit_type=enterprise&physical_region_path=32&variable=count&shown=count,employees,turnover");
  const baerum = page.locator('[data-region-spider="32.01"] [data-region-spider-node]');
  await expect(baerum).toHaveCount(3);
  const row = page.locator('[data-drilldown-map-row="32.01"] td');
  const [count, employees] = (await row.allInnerTexts()).slice(1, 3);
  await expect(baerum.nth(0)).toHaveAttribute("aria-label", `Bærum: ${count} units`);
  await expect(baerum.nth(1)).toHaveAttribute("aria-label", `Bærum: ${employees} employees`);
});

test("a region with no regions below lists Top Units' units, and its one circle has the legs", async ({ signedIn: page }) => {
  await page.goto("/reports/map?unit_type=enterprise&physical_region_path=34.01&variable=count&shown=count,employees,turnover");
  await expect(page.locator('[data-region-spider="34.01"] [data-region-spider-node]')).toHaveCount(3);
  const mapRows = page.locator("[data-reports-map-region-unit]");
  await expect(mapRows.first()).toBeVisible();
  const mapIds = await mapRows.evaluateAll((rows) => rows.map((r) => Number(r.getAttribute("data-reports-map-region-unit"))));

  // Top Units for the same filters and variable: its bars are the units of its own request.
  const topUnits = page.waitForResponse((r) => r.url().includes("/rest/statistical_unit?") && r.url().includes("limit=15"));
  await page.goto("/reports/top-units?unit_type=enterprise&physical_region_path=34.01&variable=employees");
  const bars = (await (await topUnits).json()) as { unit_id: number }[];
  expect(mapIds).toEqual(bars.map((u) => u.unit_id));
});

test("Statistical Units opens Search with the Map's filters, and Back returns to the Map", async ({ signedIn: page }) => {
  const mapUrl = "/reports/map?unit_type=enterprise&physical_region_path=46&variable=employees&order=asc";
  await page.goto(mapUrl);
  await page.locator("[data-reports-map-search]").click();
  await page.waitForURL(/\/search\?/);
  const search = new URL(page.url()).searchParams;
  expect({ unit_type: search.get("unit_type"), region: search.get("physical_region_path"), order: search.get("order") }).toEqual({
    unit_type: "enterprise",
    region: "46",
    order: "employees.asc",
  });
  await page.goBack();
  await page.waitForURL(/\/reports\/map\?/);
  expect(new URL(page.url()).search).toBe(new URL(mapUrl, page.url()).search);
});

test("the Reports menu groups the reports, and Top Units is its own page under the Map's filters", async ({ signedIn: page }) => {
  await page.goto("/reports/map?unit_type=enterprise&physical_region_path=46&variable=employees");
  const groups = page.locator("[data-reports-menu-group]");
  await expect(groups).toHaveCount(2);
  const menu = await groups.evaluateAll((gs) =>
    gs.map((g) => [g.getAttribute("data-reports-menu-group"), [...g.querySelectorAll("a")].map((a) => a.textContent)])
  );
  expect(menu).toEqual([
    ["Over time", ["Units", "Changes", "Variables"]],
    ["Insight", ["Drilldown", "Map", "Top Units"]],
  ]);
  // The toggle carries the filters to Top Units' own address, which the menu marks as the page shown.
  await page.locator('[data-reports-view-option="top"]').click();
  await page.waitForURL(/\/reports\/top-units\?/);
  expect(new URL(page.url()).searchParams.get("physical_region_path")).toBe("46");
  await expect(page.locator('[data-reports-menu] a[aria-current="page"]')).toHaveText("Top Units");
});

// c71es0 (owner 2026-11-29 19:59, 20:02): Drilldown, Map and Top Units are three views of the same
// filtered units. The toggle between them keeps every filter, as Search's List | Map does; the
// menu starts a report afresh.
const FILTERS = {
  unit_type: "legal_unit",
  physical_region_path: "46",
  primary_activity_category_path: "C",
  sector_path: "innl.a_ikke_fin",
  legal_form_code: "AS",
  status_code: "active",
  physical_country: "167",
};
const filterQuery = new URLSearchParams(FILTERS).toString();
const filtersOf = (url: string) => {
  const params = new URL(url).searchParams;
  return Object.fromEntries(Object.keys(FILTERS).map((k) => [k, params.get(k)]));
};

test("the Drilldown asks for its figures under every filter in the address", async ({ signedIn: page }) => {
  const request = page.waitForRequest((r) => r.url().includes("/rest/rpc/statistical_unit_facet_drilldown"));
  await page.goto(`/reports/drilldown?${filterQuery}`);
  const asked = Object.fromEntries(new URL((await request).url()).searchParams);
  expect(asked).toMatchObject({
    unit_type: "legal_unit",
    region_path: "46",
    activity_category_path: "C",
    sector_path: "innl.a_ikke_fin",
    legal_form_id: "51",
    status_id: "1",
    country_id: "167",
  });
  // The filter bar names the filters it does not draw as panels, each with its own way to lift it.
  await expect(page.locator("[data-reports-filters] [data-reports-filter]")).toHaveText([
    /Region/,
    /Activity/,
    /Sector/,
    /Legal form/,
    /Status/,
    /Country/,
  ]);
});

test("the view toggle carries every filter between Drilldown, Map and Top Units, and Back returns", async ({ signedIn: page }) => {
  await page.goto(`/reports/drilldown?${filterQuery}&measure=employees`);
  const toggle = page.locator("[data-reports-view]");
  await expect(toggle.locator("[data-reports-view-option]")).toHaveText(["Drilldown", "Map", "Top Units"]);

  await toggle.locator('[data-reports-view-option="map"]').click();
  await page.waitForURL(/\/reports\/map\?/);
  expect(filtersOf(page.url())).toEqual(FILTERS);
  // What the Drilldown's bars measured is what the Map draws.
  expect(new URL(page.url()).searchParams.get("variable")).toBe("employees");

  await toggle.locator('[data-reports-view-option="top"]').click();
  await page.waitForURL(/\/reports\/top-units\?/);
  expect(filtersOf(page.url())).toEqual(FILTERS);

  await toggle.locator('[data-reports-view-option="drilldown"]').click();
  await page.waitForURL(/\/reports\/drilldown\?/);
  expect(filtersOf(page.url())).toEqual(FILTERS);
  expect(new URL(page.url()).searchParams.get("measure")).toBe("employees");

  await page.goBack();
  await page.waitForURL(/\/reports\/top-units\?/);
  expect(filtersOf(page.url())).toEqual(FILTERS);
});

test("on a phone the Reports menu folds into a row of links and the report uses the width", async ({ signedIn: page }) => {
  await page.setViewportSize({ width: 400, height: 850 });
  await page.goto("/reports/map?unit_type=enterprise&variable=employees");
  const folded = page.locator("[data-reports-menu-folded]");
  await expect(folded).toBeVisible();
  await expect(folded.locator("a[aria-current=page]")).toBeInViewport();
  const widths = await page.evaluate(() => ({ scroll: document.documentElement.scrollWidth, view: innerWidth }));
  expect(widths.scroll).toBe(widths.view);
  await folded.locator("a", { hasText: "Drilldown" }).click();
  await page.waitForURL(/\/reports\/drilldown/);
});
