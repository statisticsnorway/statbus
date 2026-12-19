import { test, expect, rest } from "./fixtures";

/**
 * 3y64xw: Getting started > Country preselects the country the installer was given, the one whose
 * iso_2 is the deployment slot code, when no country is saved yet. The guest is installed as
 * United Nations (un), but its demo data (samples/norway/getting-started.sql) already saved Norway
 * in settings, and settings.country_id is NOT NULL, so "no country" is "no settings row". The spec
 * removes that row through /rest as the admin, reads the page, and writes the same row back.
 * Nothing on the page saves: the user still confirms.
 */
type Settings = {
  activity_category_standard_id: number;
  country_id: number;
  region_version_id: number;
  partition_count_target: number;
};

test("with no country saved, the installed country is preselected and nothing is saved", async ({
  signedIn: page,
}) => {
  const before = await rest<Settings[]>(
    page,
    "settings?select=activity_category_standard_id,country_id,region_version_id,partition_count_target"
  );
  if (before.length > 0) {
    const removed = await page.request.delete("/rest/settings?id=gt.0");
    expect(removed.ok(), await removed.text()).toBeTruthy();
  }
  try {
    await page.goto("/getting-started/country");
    await expect(
      page.getByRole("combobox").filter({ hasText: "United Nations" })
    ).toBeVisible();
    expect(await rest<unknown[]>(page, "settings?select=id")).toHaveLength(0);
  } finally {
    if (before.length > 0) {
      const restored = await page.request.post("/rest/settings", {
        data: before[0],
      });
      expect(restored.ok(), await restored.text()).toBeTruthy();
    }
  }
});
