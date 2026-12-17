import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect, rest, startImportJob, LEGAL_UNITS } from "./fixtures";

// 5necw2: a code of kind missing (public.region_kind) is the list's code for no region. The import
// stores a unit given it with no region, so the unit's page shows "No region" with a note naming
// the codes stored that way, its Region list does not offer them, and the search's Region filter
// Missing names them too. The spec makes its own missing code, imports one unit on it and one on a
// regular region, and removes the job, units' region and code afterwards.
const MISSING = {
  path: "84",
  name: "Kindcheck5necw2 not given",
  kind: "missing",
};

test("a unit imported with a missing code has no region, and its page says why", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(240_000);
  const stored = await page.request.post("/rest/region_upload", {
    data: [MISSING],
  });
  expect(stored.ok(), `POST region_upload: ${stored.status()}`).toBeTruthy();
  const [regular] = await rest<{ code: string }[]>(
    page,
    "region?select=code&kind=eq.regular&code=not.is.null&level=eq.2&order=path&limit=1"
  );
  const job = await startImportJob(
    page,
    `5necw2 no region ${e2eMarker}`,
    LEGAL_UNITS
  );
  const stamp = Date.now() % 1_000_000;
  const idents = { missing: `5n${stamp}m`, regular: `5n${stamp}r` };
  const file = join(mkdtempSync(join(tmpdir(), "5necw2-")), "units.csv");
  writeFileSync(
    file,
    "tax_ident,name,physical_address_part1,physical_region_code\n" +
      `${idents.missing},No Region ${e2eMarker},Storgata 1,84\n` +
      `${idents.regular},With Region ${e2eMarker},Storgata 2,${regular.code}\n`
  );
  await page.locator("#file-upload").setInputFiles(file);
  const upload = page.waitForResponse((r) =>
    r.url().includes("/api/import/upload")
  );
  await page.getByRole("button", { name: /^Upload/ }).click();
  expect((await upload).status()).toBe(200);

  try {
    // The missing code's row carries the missing-region warning, so a job that reviews warnings
    // waits; its data page approves both rows.
    let state = "";
    await expect(async () => {
      [{ state }] = await rest<{ state: string }[]>(
        page,
        `import_job?select=state&id=eq.${job.id}`
      );
      expect(["finished", "waiting_for_review"]).toContain(state);
    }).toPass({ timeout: 200_000, intervals: [2000] });
    if (state === "waiting_for_review") {
      await page.goto(`/import/jobs/${job.slug}/data`);
      await page
        .getByRole("button", { name: "Approve OK and warning rows (2)" })
        .click();
      await expect(async () => {
        const [j] = await rest<{ state: string }[]>(
          page,
          `import_job?select=state&id=eq.${job.id}`
        );
        expect(j.state).toBe("finished");
      }).toPass({ timeout: 200_000, intervals: [2000] });
    }

    const [{ data_table_name }] = await rest<{ data_table_name: string }[]>(
      page,
      `import_job?select=data_table_name&id=eq.${job.id}`
    );
    const rows = await rest<
      {
        tax_ident_raw: string;
        physical_region_id: number | null;
        warnings: Record<string, unknown>;
      }[]
    >(
      page,
      `${data_table_name}?select=tax_ident_raw,physical_region_id,warnings&order=row_id`
    );
    expect(
      rows.map((r) => [r.tax_ident_raw, r.physical_region_id !== null])
    ).toEqual([
      [idents.missing, false],
      [idents.regular, true],
    ]);
    // The missing code is no region, warned as a missing region, not as an unknown code.
    expect(rows[0].warnings).toMatchObject({ physical_region_code_raw: null });

    const [unit] = await rest<{ legal_unit_id: number }[]>(
      page,
      `external_ident?select=legal_unit_id&ident=eq.${idents.missing}`
    );
    await page.goto(`/legal-units/${unit.legal_unit_id}`);
    const region = page
      .locator('input[type="hidden"][name="region_id"]')
      .locator("..");
    await expect(region).toContainText("No region");
    const note = page.locator('[data-select-note="region_id"]');
    await expect(note).toContainText(`84 (${MISSING.name})`);
    await expect(note).toContainText("stored as no region");

    // Editing the location: the list offers No region and the regular codes, not the missing one.
    await page
      .locator("form")
      .filter({ hasText: "Physical Location" })
      .getByRole("button")
      .filter({ has: page.locator("svg.lucide-pencil") })
      .click();
    await region.getByRole("combobox").click();
    await page.getByPlaceholder("Search...").fill("Kindcheck5necw2");
    await expect(
      page.getByRole("option", { name: new RegExp(MISSING.name) })
    ).toHaveCount(0);
    await page.getByPlaceholder("Search...").fill("No region");
    await expect(page.getByRole("option", { name: "No region" })).toHaveCount(
      1
    );
    await page.keyboard.press("Escape");

    // The search's Region filter: Missing names the codes stored as no region.
    await page.goto("/search");
    await page
      .getByRole("button", { name: /^Region/ })
      .first()
      .click();
    await expect(page.locator("[data-region-missing-info]")).toHaveAttribute(
      "title",
      new RegExp(`84 \\(${MISSING.name}\\).*stored as no region`)
    );
  } finally {
    await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
    // The units stay (an import is not undone by deleting its job); the code goes once no
    // location names it, which a missing code never is.
    const removed = await page.request.delete(
      `/rest/region?path=eq.${MISSING.path}`
    );
    expect(removed.ok(), `DELETE region: ${removed.status()}`).toBeTruthy();
  }
});
