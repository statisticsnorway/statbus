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

// "Clone job for re-upload", from a job's data page, starts a new job for the same definition and
// dates, to upload the file again; it gives the new job its source's answer for empty cells. The new
// job has no comment of its own, so the test deletes it by id; the fixture deletes the source.
test("the palette's clone keeps its source's answer for empty cells", async ({ signedIn: page, e2eMarker }) => {
  type Job = { id: number; slug: string; empty_cells: string };
  const [definition] = await rest<{ id: number }[]>(
    page,
    "import_definition?select=id&slug=eq.establishment_for_lu_source_dates"
  );
  const created = await page.request.post("/rest/import_job?select=id,slug", {
    headers: { Prefer: "return=representation" },
    data: {
      definition_id: definition.id,
      edit_comment: e2eMarker,
      empty_cells: "upsert",
    },
  });
  expect(created.status()).toBe(201);
  const [source] = (await created.json()) as Job[];
  const stated = await page.request.post("/rest/rpc/import_job_accept_upload_columns", {
    data: {
      p_job_id: source.id,
      p_column_names: ["tax_ident", "legal_unit_tax_ident", "name", "latitude", "longitude", "valid_from", "valid_to"],
    },
  });
  expect(stated.status()).toBe(200);

  await page.goto(`/import/jobs/${source.slug}/data`);
  await page.getByRole("button", { name: "Menu" }).click();
  await page.getByRole("option", { name: /Clone job for re-upload/ }).click();
  await page.getByRole("option", { name: "Always review" }).click();

  await page.waitForURL(/\/upload\/import_job_\d+/);
  const slug = page.url().split("/").pop()!;
  const [clone] = await rest<Job[]>(page, `import_job?select=id,slug,empty_cells&slug=eq.${slug}`);
  try {
    expect(clone.id).not.toBe(source.id);
    expect(clone).toMatchObject({ empty_cells: "upsert" });
  } finally {
    expect((await page.request.delete(`/rest/import_job?id=eq.${clone.id}`)).ok()).toBeTruthy();
  }
});
