import { execSync } from "node:child_process";
import { test, expect, rest } from "./fixtures";

const psql = (sql: string) =>
  execSync("cd .. && ./sb psql -At -v ON_ERROR_STOP=1", { input: sql, encoding: "utf8" });

/**
 * me90tg: a search filter shows each list row's current name with its code. Renaming a used data source
 * in its admin page shows in the Data Source filter at once, with no worker run in between; the Country
 * filter lists the installation's own country first. It needs a custom data source (a shipped row
 * keeps its name) in the list of sources units use, and units in more than one country. The source
 * e2eds is made here through ./sb psql when the instance lacks it, and entered in
 * public.data_source_used_row, the list the worker derives from units' sources, as a unit carrying it
 * would put it there; both are removed afterwards when this test made them.
 */
let madeSource = false;
test.beforeAll(() => {
  madeSource =
    psql(`WITH made AS (
  INSERT INTO public.data_source (code, name, enabled, custom) VALUES ('e2eds', 'E2E data source', true, true)
  ON CONFLICT DO NOTHING RETURNING id)
INSERT INTO public.data_source_used_row (id) SELECT id FROM made RETURNING id;`).trim() !== "";
});
test.afterAll(() => {
  if (madeSource)
    psql(`DELETE FROM public.data_source_used_row WHERE id = (SELECT id FROM public.data_source WHERE code = 'e2eds' AND custom);
DELETE FROM public.data_source WHERE code = 'e2eds' AND custom;`);
});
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
