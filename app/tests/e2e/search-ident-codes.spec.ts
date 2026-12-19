import { test, expect, rest } from "./fixtures";

// f51dxt (owner 2026-12-02): while choosing and typing an identifier on /search a person sees each
// identifier type's code after its name, as the applied badge, the URL and the import column use it.
// The table's Name header shows the codes only (w6v58p).
test("the Identifiers popover and the table header show each identifier type's name and code, the header its code", async ({
  signedIn: page,
}) => {
  const types = await rest<{ code: string; name: string; shape: string }[]>(
    page,
    "external_ident_type_enabled?select=code,name,shape&order=priority"
  );
  expect(types.length).toBeGreaterThan(1);
  await page.goto("/search");

  // w6v58p: the Name header lists the identifiers by code only, as a file names its columns.
  const header = page.locator("thead th").first();
  await expect(header.locator("small")).toHaveText(
    types.map((t) => t.code).join("|")
  );

  await page.getByRole("button", { name: /Identifiers/ }).click();
  const popover = page.locator("[data-radix-popper-content-wrapper]");
  for (const t of types) {
    await expect(popover.locator(`[data-ident-code="${t.code}"]`)).toHaveText(
      `${t.name}${t.code}`
    );
    if (t.shape !== "hierarchical") {
      await expect(popover.locator(`input#${t.code}`)).toHaveAttribute(
        "placeholder",
        `Search by ${t.name} (${t.code})`
      );
    }
  }
  await page.screenshot({
    path: `../tmp/f51dxt-${test.info().project.name}.png`,
  });
});
