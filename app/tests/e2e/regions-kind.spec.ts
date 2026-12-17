import { test, expect, rest } from "./fixtures";

// 5necw2: a region says what its code is to a unit (public.region_kind): regular, auxiliary (a
// real code outside any region) or missing (the code for no region). /regions shows each row's
// kind, explains the three kinds above the list and names the codes stored as no region; with
// Advanced on, only a regular region offers a centre. The regions are uploaded through
// region_upload, as a file would be, and deleted afterwards.
const NAME = "Kindcheck5necw2";
const REGIONS = [
  { path: "81", name: `${NAME} regular`, kind: "regular" },
  { path: "82", name: `${NAME} shelf`, kind: "auxiliary" },
  { path: "83", name: `${NAME} not given`, kind: "missing" },
];

test("/regions shows each region's kind, explains the kinds and offers a centre only for a regular region", async ({
  signedIn: page,
}) => {
  const stored = await page.request.post("/rest/region_upload", {
    data: REGIONS,
  });
  expect(stored.ok(), `POST region_upload: ${stored.status()}`).toBeTruthy();
  try {
    const kinds = await rest<{ path: string; kind: string }[]>(
      page,
      "region?select=path,kind&path=in.(81,82,83)&order=path"
    );
    expect(kinds).toEqual(REGIONS.map(({ path, kind }) => ({ path, kind })));

    await page.goto("/regions");
    // The switch starts from the stored regions once they load; set it after that, or it flips back.
    await page.waitForLoadState("networkidle");
    // The switch starts from the stored regions once they load (a kind other than regular turns it
    // on), so it is turned on until it stays on, not read once while the page still loads.
    const show = page.getByRole("switch", { name: "Advanced" });
    await expect(async () => {
      if ((await show.getAttribute("data-state")) !== "checked") await show.click();
      await expect(show).toHaveAttribute("data-state", "checked", { timeout: 1000 });
    }).toPass({ timeout: 15_000 });
    const explained = page.locator("[data-region-kinds-explained]");
    await expect(explained).toContainText("Regular");
    await expect(explained).toContainText("Auxiliary");
    await expect(explained.locator("[data-region-kinds-missing]")).toContainText(
      `83 (${NAME} not given)`
    );

    await page.getByPlaceholder("Filter by name").fill(NAME);

    const kindCell = (path: string) =>
      page.locator(`[data-region-row="${path}"] [data-region-kind-cell]`);
    await expect(kindCell("81")).toHaveText("Regular");
    await expect(kindCell("82")).toHaveText("Auxiliary");
    await expect(kindCell("83")).toHaveText("Missing");

    const cell = (path: string) =>
      page.locator(`[data-region-row="${path}"] [data-region-coordinates]`);
    await expect(cell("81")).toContainText("Not set");
    // Owner 2026-12-17: a region without a centre offers one plain action, Place on map, in words;
    // there is nothing to show on the map yet, so no greyed map button asks to be clicked.
    const place = cell("81").getByRole("button", { name: `Place ${NAME} regular on the map` });
    await expect(place).toBeVisible();
    await expect(place).toHaveText("Place on map");
    await expect(cell("81").locator("[data-region-show]")).toHaveCount(0);
    await expect(cell("82")).toHaveText("No place on the map");
    await expect(cell("82").locator("button")).toHaveCount(0);
    await expect(cell("83")).toHaveText("Stored as no region");
    await expect(cell("83").locator("button")).toHaveCount(0);
  } finally {
    const removed = await page.request.delete(
      "/rest/region?path=in.(81,82,83)"
    );
    expect(removed.ok(), `DELETE region: ${removed.status()}`).toBeTruthy();
  }
});
