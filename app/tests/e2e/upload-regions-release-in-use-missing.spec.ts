import { test, expect, rest } from "./fixtures";

// 8rjgej: a region file that marks a code missing while units use it. The check says how many
// units use it and that marking it missing moves them to no region; Upload says it does both, and
// on the person's word moves them (public.region_release_units: no region, country kept, an edit
// comment in their history) and then stores the file. The spec makes its own code, puts two
// locations on it, and afterwards gives the locations their regions back and removes the code.
const CODE = { path: "85", name: "Releasecheck8rjgej" };

test("a region file marking a code in use missing warns with the unit count, then moves the units and uploads", async ({
  signedIn: page,
}) => {
  const stored = await page.request.post("/rest/region_upload", {
    data: [{ ...CODE, kind: "regular" }],
  });
  expect(stored.ok(), `POST region_upload: ${stored.status()}`).toBeTruthy();
  const [region] = await rest<{ id: number }[]>(
    page,
    `region?select=id&path=eq.${CODE.path}`
  );
  const locations = await rest<
    { id: number; region_id: number; country_id: number }[]
  >(
    page,
    "location?select=id,region_id,country_id&type=eq.physical&legal_unit_id=not.is.null&region_id=not.is.null&order=id&limit=2"
  );
  expect(locations).toHaveLength(2);
  const ids = locations.map((l) => l.id).join(",");
  const moved = await page.request.patch(`/rest/location?id=in.(${ids})`, {
    data: { region_id: region.id },
  });
  expect(moved.ok(), await moved.text()).toBeTruthy();

  try {
    await page.goto("/getting-started/upload-regions");
    await page.locator('input[type="file"]').setInputFiles({
      name: "regions.csv",
      mimeType: "text/csv",
      buffer: Buffer.from(`path,kind\n${CODE.path},missing\n`, "utf-8"),
    });
    await expect(
      page.locator(`[data-region-in-use="${CODE.path}"]`)
    ).toHaveText(
      `2 units use ${CODE.path} ${CODE.name}; marking it missing moves them to no region.`,
      { timeout: 30_000 }
    );
    await page
      .getByRole("button", { name: "Move 2 units to no region and upload" })
      .click();
    await page.waitForURL(/upload-custom-sectors/);

    const [after] = await rest<{ kind: string }[]>(
      page,
      `region?select=kind&path=eq.${CODE.path}`
    );
    expect(after.kind).toBe("missing");
    const released = await rest<
      {
        id: number;
        region_id: number | null;
        country_id: number;
        edit_comment: string;
      }[]
    >(
      page,
      `location?select=id,region_id,country_id,edit_comment&id=in.(${ids})&order=id`
    );
    expect(released).toEqual(
      locations.map((l) => ({
        id: l.id,
        region_id: null,
        country_id: l.country_id,
        edit_comment: `Region ${CODE.path} ${CODE.name} released to no region`,
      }))
    );
  } finally {
    for (const l of locations) {
      const back = await page.request.patch(`/rest/location?id=eq.${l.id}`, {
        data: { region_id: l.region_id },
      });
      expect(back.ok(), await back.text()).toBeTruthy();
    }
    const removed = await page.request.delete(
      `/rest/region?path=eq.${CODE.path}`
    );
    expect(removed.ok(), `DELETE region: ${removed.status()}`).toBeTruthy();
  }
});
