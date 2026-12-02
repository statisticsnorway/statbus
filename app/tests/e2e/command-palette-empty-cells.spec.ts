import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest } from "./fixtures";

// dbmsxy: the command palette's advanced "Create import job from definition" asks, after the review
// mode, what an empty cell does: as the definition says (the default), Empty keeps or Empty clears.
// The job records the answer, and its upload page opens with Advanced showing an answer that differs
// from the definition's.
test("the palette creates a job whose empty cells clear, and the upload page shows that choice", async ({
  signedIn: page,
}) => {
  await page.goto("/import");
  // The top bar's ☰ Menu opens the command palette, as a person clicks it (p9xte6).
  await page.getByRole("button", { name: "Menu" }).click();
  await page.getByRole("option", { name: /Create import job from definition/ }).click();
  await page.getByRole("option", { name: /Establishments for LU \(Source Dates\)/ }).click();
  await page.getByRole("option", { name: "Always review" }).click();
  await expect(page.getByRole("option", { name: /As the definition says/ })).toBeVisible();
  await page.getByRole("option", { name: /^Empty clears/ }).click();

  await page.waitForURL(/\/upload\/import_job_\d+/);
  const slug = page.url().split("/").pop()!;
  const [job] = await rest<{ id: number; empty_cells: string }[]>(page, `import_job?select=id,empty_cells&slug=eq.${slug}`);
  try {
    expect(job).toMatchObject({ empty_cells: "upsert" });
    const file = join(mkdtempSync(join(tmpdir(), "palette-")), "f.csv");
    writeFileSync(file, "tax_ident,legal_unit_tax_ident,name,birth_date,valid_from,valid_to\n900000003,900000000,Shop,,2026-01-01,infinity\n");
    await page.locator("#file-upload").setInputFiles(file);
    await expect(page.locator('[data-upload-mode-option="advanced"]')).toHaveAttribute("aria-checked", "true");
    await expect(page.locator('[data-empty-cells-option="upsert"]')).toBeChecked();
  } finally {
    await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  }
});
