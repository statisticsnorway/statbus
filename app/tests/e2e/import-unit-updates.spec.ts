import type { Page } from "@playwright/test";
import { test, expect, rest, startImportJob, UNIT_UPDATES, LEGAL_UNITS, ESTABLISHMENTS } from "./fixtures";

// 8p81cc: Update Units starts a Unit Update job (mode generic_unit). The command palette opens its
// start page; the job's upload page lists the columns its definition reads before a file is chosen,
// and only the Source Dates definition asks for valid_from and valid_to. The jobs list links the job
// to that upload page.

async function definitionColumns(page: Page, definitionSlug: string) {
  const [definition] = await rest<{ id: number }[]>(page, `import_definition?select=id&slug=eq.${definitionSlug}`);
  const columns = await rest<{ column_name: string }[]>(
    page,
    `import_source_column?select=column_name&definition_id=eq.${definition.id}&order=priority`
  );
  return { id: definition.id, columns: columns.map((c) => c.column_name) };
}

test("the palette opens Update Units, whose job uploads on a page listing its definition's columns", async ({
  signedIn: page,
  e2eMarker,
}) => {
  await page.goto("/import");
  await page.getByRole("button", { name: "Menu" }).click();
  await page.getByRole("option", { name: "Update Units" }).click();
  await page.waitForURL("**/import/unit-updates");

  const job = await startImportJob(page, `8p81cc job provided ${e2eMarker}`, UNIT_UPDATES);
  expect(page.url()).toContain(`/import/unit-updates/upload/${job.slug}`);
  const [created] = await rest<{ import_definition: { slug: string } }[]>(
    page,
    `import_job?select=import_definition(slug)&id=eq.${job.id}`
  );
  expect(created.import_definition.slug).toBe("generic_unit_stats_update_job_provided");

  const { columns } = await definitionColumns(page, "generic_unit_stats_update_job_provided");
  const listed = page.locator("[data-definition-columns]");
  await expect(listed).toHaveAttribute("data-definition-columns", columns.join(","));
  for (const column of ["tax_ident", "latitude", "longitude", "email_address", "phone_number"])
    await expect(listed).toContainText(column);
  await expect(page.locator("[data-definition-needs-dates]")).toHaveCount(0);

  await page.goto("/import/jobs");
  await expect(page.locator(`a[href="/import/unit-updates/upload/${job.slug}"]`).first()).toBeVisible();
});

test("a Unit Update job of the Source Dates definition asks for valid_from and valid_to", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const { id, columns } = await definitionColumns(page, "generic_unit_stats_update_source_dates");
  const created = await page.request.post("/rest/import_job?select=id,slug", {
    headers: { Prefer: "return=representation" },
    data: { definition_id: id, edit_comment: `8p81cc source dates ${e2eMarker}` },
  });
  expect(created.ok(), await created.text()).toBeTruthy();
  const [job] = (await created.json()) as { id: number; slug: string }[];

  await page.goto(`/import/unit-updates/upload/${job.slug}`);
  await expect(page.locator("[data-definition-columns]")).toHaveAttribute(
    "data-definition-columns",
    columns.join(",")
  );
  await expect(page.locator("[data-definition-needs-dates]")).toHaveText(
    "This import requires valid_from and valid_to date columns in ISO format (YYYY-MM-DD)."
  );
});

// 8p81cc: 'Update legal units' and 'Update establishments' start a job of that type whose upload
// page opens in Advanced with Update only chosen.
for (const { item, kind } of [
  { item: "Update legal units", kind: LEGAL_UNITS },
  { item: "Update establishments", kind: ESTABLISHMENTS },
]) {
  test(`the palette's '${item}' opens the upload page in Advanced with Update only chosen`, async ({
    signedIn: page,
    e2eMarker,
  }) => {
    await page.goto("/import");
    await page.getByRole("button", { name: "Menu" }).click();
    await page.getByRole("option", { name: item, exact: true }).click();
    await page.waitForURL(`**${kind.path}?strategy=update_only`);

    const updateKind = { ...kind, path: `${kind.path}?strategy=update_only` };
    const job = await startImportJob(page, `8p81cc ${item} ${e2eMarker}`, updateKind);
    expect(page.url()).toContain(`${kind.path}/upload/${job.slug}?strategy=update_only`);
    await page.locator("#file-upload").setInputFiles({
      name: "update.csv",
      mimeType: "text/csv",
      buffer: Buffer.from("tax_ident,latitude,longitude\n2212760144,0.35,32.58\n"),
    });
    await expect(page.getByRole("radio", { name: "Advanced" })).toBeChecked();
    await expect(page.locator('[data-units-option="update_only"]')).toBeChecked();
  });
}
