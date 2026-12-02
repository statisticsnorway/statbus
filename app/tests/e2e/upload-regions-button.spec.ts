import { test, expect } from "./fixtures";

// q80rt2: on Getting started > Upload regions, a picked file is checked at once, and the step that
// sends it is the button Upload (beside Cancel). The test cancels, so the slot's regions are kept.
test("a picked region file is uploaded with the Upload button", async ({
  signedIn: page,
}) => {
  await page.goto("/getting-started/upload-regions");
  const csv = "path,name\n99.97,Upload button check region\n";
  await page.locator('input[type="file"]').setInputFiles({
    name: "regions.csv",
    mimeType: "text/csv",
    buffer: Buffer.from(csv, "utf-8"),
  });
  await expect(page.locator("[data-region-upload-check]")).toBeVisible({
    timeout: 30_000,
  });
  await expect(
    page.getByRole("button", { name: "Upload", exact: true })
  ).toBeVisible();
  await page.getByRole("button", { name: "Cancel" }).click();
  await expect(
    page.getByRole("button", { name: "Upload", exact: true })
  ).toHaveCount(0);
});
