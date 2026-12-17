import { unzipSync, strFromU8 } from "fflate";
import { readFile } from "node:fs/promises";
import { test, expect } from "./fixtures";

// 5necw2 (owner 2026-12-17): Upload regions is simple, path and name, until the switch Advanced is
// on; then the file can also say each region's kind and its centre, and the advanced example file
// has every column, its Excel copy offering the kinds as a dropdown.
test("Advanced on Upload regions adds the kind and the coordinates", async ({
  signedIn: page,
}) => {
  await page.goto("/getting-started/upload-regions");
  // The switch starts from the stored regions once they load; set it after that, or it flips back.
  await page.waitForLoadState("networkidle");
  const file = page.locator("[data-upload-regions-file]");
  const advanced = page.getByRole("switch", { name: "Advanced" });
  await expect(advanced).toBeVisible();

  if ((await advanced.getAttribute("aria-checked")) === "true")
    await advanced.click();
  await expect(
    file.getByText("One row per region, with two columns")
  ).toBeVisible();
  await expect(file.locator("code", { hasText: /^kind$/ })).toHaveCount(0);
  await expect(file.locator("code", { hasText: /^latitude$/ })).toHaveCount(0);
  await expect(
    page.locator('[data-example-downloads="regions_advanced_demo"]')
  ).toHaveCount(0);

  await advanced.click();
  await expect(file.locator("code", { hasText: /^kind$/ })).toBeVisible();
  await expect(file.locator("code", { hasText: /^latitude$/ })).toBeVisible();
  const example = page.locator(
    '[data-example-downloads="regions_advanced_demo"]'
  );
  await expect(example).toBeVisible();

  const download = page.waitForEvent("download");
  await example.getByRole("button", { name: "Excel" }).click();
  const saved = await (await download).path();
  const sheet = strFromU8(
    unzipSync(new Uint8Array(await readFile(saved!)))[
      "xl/worksheets/sheet1.xml"
    ]
  );
  // The kind column (C) offers the three kinds; 99 is missing in the example.
  expect(sheet).toMatch(/<dataValidation type="list"[^>]*sqref="C2:C\d+"/);
  expect(sheet).toContain("&quot;regular,auxiliary,missing&quot;");
  expect(sheet).toMatch(/numberStoredAsText="1"/);
});
