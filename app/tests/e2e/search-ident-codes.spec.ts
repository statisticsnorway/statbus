import { test, expect, rest } from "./fixtures";

// f51dxt (owner 2026-12-02): while choosing and typing an identifier on /search a person sees each
// identifier type's code after its name, as the applied badge, the URL and the import column use it.
test("the Identifiers popover and the table header show each identifier type's name and code", async ({
  signedIn: page,
}) => {
  const types = await rest<{ code: string; name: string; shape: string }[]>(
    page,
    "external_ident_type_enabled?select=code,name,shape&order=priority"
  );
  expect(types.length).toBeGreaterThan(1);
  await page.goto("/search");

  const header = page.locator("thead th").first();
  for (const t of types) {
    await expect(header.locator(`[data-ident-code="${t.code}"]`)).toHaveText(
      `${t.name}${t.code}`
    );
  }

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
