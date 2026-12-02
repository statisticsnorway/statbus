import { test, expect, rest } from "./fixtures";

/**
 * me90tg: a search filter shows each list row's current name with its code. Renaming a used data source
 * in its admin page shows in the Data Source filter at once, with no worker run in between; the Country
 * filter lists the installation's own country first. Needs a custom data source with code e2eds that
 * units use (a shipped row keeps its name) and units in more than one country.
 */
test("a renamed data source shows in the search filter with its code; the own country is first", async ({
  signedIn: page,
}) => {
  const [source] = await rest<{ id: number; name: string }[]>(
    page,
    "data_source?code=eq.e2eds&select=id,name"
  );
  expect(source, "a custom data source e2eds that units use").toBeDefined();
  const renamed = `E2E renamed ${Date.now()}`;

  const rename = async (name: string) => {
    await page.goto("/admin/data-sources");
    await page
      .getByRole("row", { name: /e2eds/ })
      .getByRole("button")
      .first()
      .click();
    await page.getByLabel("Name").fill(name);
    await page.getByRole("button", { name: "Save changes" }).click();
    await expect(
      page.getByRole("row", { name: new RegExp(name) })
    ).toBeVisible();
  };

  try {
    await rename(renamed);

    await page.goto("/search");
    await page.getByRole("button", { name: "Data Source" }).click();
    await expect(
      page.getByRole("option", { name: `${renamed} (e2eds)` })
    ).toBeVisible();
    await page.keyboard.press("Escape");

    const [settings] = await rest<{ country_id: number }[]>(
      page,
      "settings?select=country_id"
    );
    const countries = await rest<{ id: number; name: string; iso_2: string }[]>(
      page,
      "country_used?select=id,name,iso_2"
    );
    const own = countries.find((c) => c.id === settings.country_id)!;
    const other = countries.find((c) => c.id !== settings.country_id)!;
    await page.goto(`/search?physical_country=${other.id}`);
    await page.getByRole("button", { name: /^Country/ }).click();
    const options = page.getByRole("option");
    await expect(options.first()).toHaveText(`${own.name} (${own.iso_2})`);
    await expect(options).toHaveCount(countries.length);
  } finally {
    await rename(source.name);
  }
});
