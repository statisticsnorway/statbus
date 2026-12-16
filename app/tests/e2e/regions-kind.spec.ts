import { test, expect, rest } from "./fixtures";

// 5necw2: a region says what its code is (public.region_kind). On /regions, with Coordinates on, a
// code with no place shows 'No place' and a 'not stated' code 'Not stated', neither with a way to
// show or set a centre; a place without a centre offers Place on map. The regions are uploaded
// through region_upload, as a file would be, and deleted afterwards.
const NAME = "Kindcheck5necw2";
const REGIONS = [
  { path: "81", name: `${NAME} place`, kind: "place" },
  { path: "82", name: `${NAME} shelf`, kind: "no_place" },
  { path: "83", name: `${NAME} not stated`, kind: "unknown" },
];

test("/regions shows No place for a no_place region and offers Place on map only for a place without a centre", async ({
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
    const show = page.locator("[data-regions-show-coordinates]");
    await expect(show).toBeVisible();
    if ((await show.getAttribute("data-state")) !== "checked")
      await show.click();
    await page.getByPlaceholder("Filter by name").fill(NAME);

    const cell = (path: string) =>
      page.locator(`[data-region-row="${path}"] [data-region-coordinates]`);
    await expect(cell("81")).toHaveAttribute("data-region-kind", "place");
    await expect(cell("81")).toContainText("Not set");
    await expect(cell("81").locator("[data-region-place]")).toHaveCount(1);
    await expect(
      cell("81").getByRole("button", { name: `Place ${NAME} place on the map` })
    ).toBeVisible();

    await expect(cell("82")).toHaveText("No place");
    await expect(cell("82").locator("button")).toHaveCount(0);

    await expect(cell("83")).toHaveText("Not stated");
    await expect(cell("83").locator("button")).toHaveCount(0);
  } finally {
    const removed = await page.request.delete(
      "/rest/region?path=in.(81,82,83)"
    );
    expect(removed.ok(), `DELETE region: ${removed.status()}`).toBeTruthy();
  }
});
