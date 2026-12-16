import { test, expect, rest } from "./fixtures";

// 5necw2 check 3: a unit on a region whose kind is unknown (the list's 'not stated' code) has no
// known region, so the Units Missing Region card and the Regions map's 'Units in <country> without
// a region' row both count it. The spec takes a region that has units, makes it unknown through
// region_upload as a file would, waits for the units to be derived again, and reads both numbers
// against quality_check_count; it puts the region back to place afterwards.
type CheckCount = { check_id: number; units: number };

async function missingRegion(
  page: Parameters<typeof rest>[0]
): Promise<number> {
  const response = await page.request.post("/rest/rpc/quality_check_count", {
    data: { valid_on: new Date().toISOString().slice(0, 10) },
  });
  expect(
    response.ok(),
    `rpc/quality_check_count: ${response.status()}`
  ).toBeTruthy();
  const counts = (await response.json()) as CheckCount[];
  return counts.find((c) => c.check_id === 1)?.units ?? 0;
}

test("a unit on an unknown region counts in Units Missing Region and in the map's units without a region", async ({
  signedIn: page,
}) => {
  test.setTimeout(180_000);
  const [located] = await rest<{ region_id: number }[]>(
    page,
    "location?select=region_id&type=eq.physical&legal_unit_id=not.is.null&region_id=not.is.null&limit=1"
  );
  expect(located, "a legal unit with a physical region").toBeTruthy();
  const [region] = await rest<{ path: string; kind: string }[]>(
    page,
    `region?select=path,kind&id=eq.${located.region_id}`
  );
  expect(region.kind).toBe("place");
  const before = await missingRegion(page);
  const setKind = async (kind: string) => {
    const stored = await page.request.post("/rest/region_upload", {
      data: [{ path: region.path, kind }],
    });
    expect(
      stored.ok(),
      `POST region_upload ${kind}: ${stored.status()}`
    ).toBeTruthy();
  };

  await setKind("unknown");
  try {
    let after = before;
    await expect
      .poll(async () => (after = await missingRegion(page)), {
        timeout: 120_000,
      })
      .toBeGreaterThan(before);

    await page.goto("/dashboard");
    const card = page.locator(`a[href*="missing_region"]`).first();
    await expect(card).toContainText(after.toLocaleString("en-US"));

    await page.goto("/search/map?domestic=true");
    const row = page.locator('[data-count="units-without-region"]');
    await expect(row).toContainText(after.toLocaleString("en-US"), {
      timeout: 30_000,
    });
  } finally {
    await setKind("place");
    await expect
      .poll(() => missingRegion(page), { timeout: 120_000 })
      .toBe(before);
  }
});
