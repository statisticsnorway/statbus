import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest } from "./fixtures";

// dbmsxy: the command palette's advanced "Create import job from definition" asks, after the review
// mode, what an empty cell does. The job records the answer, and its upload page opens with
// Advanced showing it.
test("the palette creates a job whose empty cells clear, and the upload page shows that choice", async ({
  signedIn: page,
}) => {
  await page.goto("/import");
  // The footer's Command Palette button, as a person clicks it (the shortcut is ⌘/Ctrl+Shift+K).
  await page.getByRole("button", { name: /Command Palette/ }).click();
  await page.getByRole("option", { name: /Create import job from definition/ }).click();
  await page.getByRole("option", { name: /Establishments for LU \(Source Dates\)/ }).click();
  await page.getByRole("option", { name: "Always review" }).click();
  await expect(page.getByRole("option", { name: /Choose column by column/ })).toBeVisible();
  await page.getByRole("option", { name: "An empty cell clears the stored value" }).click();

  await page.waitForURL(/\/upload\/import_job_\d+/);
  const slug = page.url().split("/").pop()!;
  const [job] = await rest<{ id: number; empty_cells: string; empty_cells_clear_columns: string[] | null }[]>(
    page,
    `import_job?select=id,empty_cells,empty_cells_clear_columns&slug=eq.${slug}`
  );
  try {
    expect(job).toMatchObject({ empty_cells: "clear", empty_cells_clear_columns: null });
    const file = join(mkdtempSync(join(tmpdir(), "palette-")), "f.csv");
    writeFileSync(file, "tax_ident,birth_date,valid_from,valid_to\n900000003,,2026-01-01,infinity\n");
    await page.locator("#file-upload").setInputFiles(file);
    await expect(page.locator("[data-upload-advanced]")).toHaveAttribute("aria-pressed", "true");
    await expect(page.getByLabel("clears the value already stored")).toBeChecked();
  } finally {
    await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  }
});

// "Clone job for re-upload", from a job's data page, gives the new job its source's answer for empty
// cells, column by column too. The fixture deletes both jobs: a clone keeps its source's edit comment.
test("the palette's clone keeps its source's per-column choice", async ({ signedIn: page, e2eMarker }) => {
  type Job = { id: number; slug: string; empty_cells: string; empty_cells_clear_columns: string[] | null };
  const [definition] = await rest<{ id: number }[]>(
    page,
    "import_definition?select=id&slug=eq.establishment_for_lu_source_dates"
  );
  const created = await page.request.post("/rest/import_job?select=id,slug", {
    headers: { Prefer: "return=representation" },
    data: {
      definition_id: definition.id,
      edit_comment: e2eMarker,
      upload_columns: ["tax_ident", "latitude", "longitude", "valid_from", "valid_to"],
      empty_cells: "per_column",
      empty_cells_clear_columns: ["latitude", "longitude"],
    },
  });
  expect(created.status()).toBe(201);
  const [source] = (await created.json()) as Job[];

  await page.goto(`/import/jobs/${source.slug}/data`);
  await page.getByRole("button", { name: /Command Palette/ }).click();
  await page.getByRole("option", { name: /Clone job for re-upload/ }).click();
  await page.getByRole("option", { name: "Always review" }).click();

  await page.waitForURL(/\/upload\/import_job_\d+/);
  const slug = page.url().split("/").pop()!;
  const [clone] = await rest<Job[]>(page, `import_job?select=id,slug,empty_cells,empty_cells_clear_columns&slug=eq.${slug}`);
  expect(clone.id).not.toBe(source.id);
  expect(clone).toMatchObject({ empty_cells: "per_column", empty_cells_clear_columns: ["latitude", "longitude"] });
});
