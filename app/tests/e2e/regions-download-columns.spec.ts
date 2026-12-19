import { readFile } from "node:fs/promises";
import { test, expect } from "./fixtures";

// 5necw2 (owner 2026-12-17): the regions download has the columns in the order Upload regions
// explains them, path, name, kind, then the coordinates, as the advanced example file has them.
test("the regions download lists path, name, kind, then the coordinates", async ({
  signedIn: page,
}) => {
  await page.goto("/regions");
  // The page settles before the menu opens: the menu locks scrolling while open, so a
  // layout shift after the click (rows or the kinds box arriving) leaves its CSV item
  // outside the viewport for good (Browser Specs 50548044281, trace: "element is outside
  // of the viewport" 224 times).
  await page.waitForLoadState("networkidle");
  await expect(
    page.getByText(/^Showing \d+-\d+ of total \d+ results$/)
  ).toBeVisible();
  await page
    .locator("[data-regions-download]")
    .getByRole("button", { name: /Download/ })
    .click();
  const download = page.waitForEvent("download");
  await page.getByRole("menuitem", { name: /CSV/ }).click();
  const csv = await readFile((await (await download).path())!, "utf-8");
  expect(csv.replace(/^\uFEFF/, "").split(/\r?\n/)[0]).toBe(
    "path,name,kind,latitude,longitude,altitude"
  );
  const example = await readFile(
    "public/demo/regions_advanced_demo.csv",
    "utf-8"
  );
  expect(example.split(/\r?\n/)[0]).toBe(
    "path,name,kind,latitude,longitude,altitude"
  );
});
