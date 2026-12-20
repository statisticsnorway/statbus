import { execSync } from "node:child_process";
import { test, expect, rest, endImportJobs } from "./fixtures";

/**
 * 07z9tt: an import cell refused by its identifier rule offers an admin "Exempt this value". It
 * asks for a reason and writes the exemption (public.external_ident_exemption), so a new import of
 * that value is accepted. The test makes its own identifier type with a rule, imports one value
 * that fails it, exempts it from the cell, and deletes the type and job after.
 */

const psql = (sql: string) =>
  execSync("cd .. && ./sb psql -At -v ON_ERROR_STOP=1", {
    input: sql,
    encoding: "utf8",
  });

test("a refused import cell exempts its value with a reason", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(240_000);
  const code = `e2e_cell_${Date.now()}`;
  const slug = `import_job_${code}`;
  const created = await page.request.post("/rest/external_ident_type", {
    headers: { Prefer: "return=representation" },
    data: {
      code,
      name: "E2E cell number",
      shape: "regular",
      priority: 910,
      enabled: true,
      value_expression: "^[0-9]{9}$",
    },
  });
  expect(created.ok(), await created.text()).toBeTruthy();
  const [identType] = (await created.json()) as { id: number }[];

  try {
    psql(`
      INSERT INTO public.import_job (slug, definition_id, default_valid_from, default_valid_to, review,
                                     user_id, edit_comment)
      SELECT '${slug}', id, '2026-01-01', 'infinity', 'never',
             (SELECT id FROM auth.user WHERE email = 'e2e.admin@statbus.org'), '07z9tt cell ${e2eMarker}'
        FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
      SELECT count(*) FROM public.import_job_accept_upload_columns(
          (SELECT id FROM public.import_job WHERE slug = '${slug}'), ARRAY['${code}', 'name']);
      INSERT INTO public.${slug}_upload (${code}, name) VALUES ('45903', 'Old number ${code}');
    `);
    await expect(async () => {
      const [job] = await rest<{ state: string }[]>(
        page,
        `import_job?select=state&slug=eq.${slug}`
      );
      expect(job.state).toBe("finished");
    }).toPass({ timeout: 180_000, intervals: [2000] });

    await page.goto(`/import/jobs/${slug}/data`);
    const cell = page.locator("[data-cell-error]").first();
    await cell.getByRole("button").click();
    await page.getByRole("button", { name: "Exempt this value" }).click();
    const form = page.getByTestId("exempt-value");
    await form
      .getByLabel("Reason for the exemption")
      .fill("Confirmed with the old register");
    await form.getByRole("button", { name: "Exempt 45903" }).click();
    await expect(page.getByTestId("exempted")).toHaveText(
      "45903 is exempt. Import the row again to store it."
    );
    expect(
      await rest<{ ident: string; reason: string }[]>(
        page,
        `external_ident_exemption?type_id=eq.${identType.id}&select=ident,reason`
      )
    ).toEqual([{ ident: "45903", reason: "Confirmed with the old register" }]);
  } finally {
    await endImportJobs(page, e2eMarker);
    const exemptions = await page.request.delete(
      `/rest/external_ident_exemption?type_id=eq.${identType.id}`
    );
    expect(exemptions.ok(), await exemptions.text()).toBeTruthy();
    const removed = await page.request.delete(
      `/rest/external_ident_type?id=eq.${identType.id}`
    );
    expect(removed.ok(), await removed.text()).toBeTruthy();
  }
});
