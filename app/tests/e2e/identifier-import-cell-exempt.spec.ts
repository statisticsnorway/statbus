import { execSync } from "node:child_process";
import { test, expect, rest, endImportJobs } from "./fixtures";

/**
 * 07z9tt: an import cell refused by its identifier rule offers an admin "Exempt this value". It
 * asks for a reason and writes the exemption (public.external_ident_exemption). The cell then
 * suggests analysing the job again (tvnn99): its button opens the command palette on Analyse again,
 * and the job analysed again accepts the value. The test makes its own identifier type with a rule,
 * imports one value that fails it into a job that waits for review, exempts it from the cell,
 * analyses the job again, and deletes the type and job after.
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
      SELECT '${slug}', id, '2026-01-01', 'infinity', 'always',
             (SELECT id FROM auth.user WHERE email = 'e2e.admin@statbus.org'), '07z9tt cell ${e2eMarker}'
        FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
      SELECT count(*) FROM public.import_job_accept_upload_columns(
          (SELECT id FROM public.import_job WHERE slug = '${slug}'), ARRAY['${code}', 'name']);
      INSERT INTO public.${slug}_upload (${code}, name) VALUES ('45903', 'Old number ${code}'),
                                                               ('45904', 'Other number ${code}');
    `);
    await expect(async () => {
      const [job] = await rest<{ state: string; error_count: number }[]>(
        page,
        `import_job?select=state,error_count&slug=eq.${slug}`
      );
      expect(job).toEqual({ state: "waiting_for_review", error_count: 2 });
    }).toPass({ timeout: 180_000, intervals: [2000] });

    await page.goto(`/import/jobs/${slug}/data`);
    const cellOf = (value: string) =>
      page.locator("[data-cell-error]").filter({ hasText: value });
    const cell = cellOf("45903");
    await cell.getByRole("button").click();
    await page.getByRole("button", { name: "Exempt this value" }).click();
    const form = page.getByTestId("exempt-value");
    await form
      .getByLabel("Reason for the exemption")
      .fill("Confirmed with the old register");
    await form.getByRole("button", { name: "Exempt 45903" }).click();
    const exempted = page.getByTestId("exempted");
    const exemptText = (value: string) =>
      `${value} is exempt. Run the Import Analysis again to clear the error.`;
    await expect(exempted).toContainText(exemptText("45903"));
    expect(
      await rest<{ ident: string; reason: string }[]>(
        page,
        `external_ident_exemption?type_id=eq.${identType.id}&select=ident,reason`
      )
    ).toEqual([{ ident: "45903", reason: "Confirmed with the old register" }]);

    // The cell reads its state from the database: closing and reopening its error, a reload, and
    // a value exempted on the type's exemptions page all show the exempt message.
    await page.keyboard.press("Escape");
    await expect(exempted).toHaveCount(0);
    await cell.getByRole("button").click();
    await expect(exempted).toContainText(exemptText("45903"));
    await expect(
      exempted.getByRole("button", { name: "Analyse again…" })
    ).toBeVisible();
    await expect(
      page.getByRole("button", { name: "Exempt this value" })
    ).toHaveCount(0);
    await page.reload();
    await cell.getByRole("button").click();
    await expect(exempted).toContainText(exemptText("45903"));

    await page.goto(`/admin/external-idents/${code}/exemptions`);
    await page.getByRole("button", { name: "Add", exact: true }).click();
    const add = page.getByTestId("add-exemption");
    await add.getByLabel("Value").fill("45904");
    await add.getByLabel("Reason").fill("Exempted on its page");
    await add.getByRole("button", { name: "Add exemption" }).click();
    await expect(page.locator('[data-exemption="45904"]')).toBeVisible();
    await page.goto(`/import/jobs/${slug}/data`);
    await cellOf("45904").getByRole("button").click();
    await expect(exempted).toContainText(exemptText("45904"));
    await page.keyboard.press("Escape");
    await cell.getByRole("button").click();

    // The suggestion opens the palette on Analyse again; Enter takes it.
    await exempted.getByRole("button", { name: "Analyse again…" }).click();
    await expect(
      page.getByRole("option", { name: /Analyse again/ })
    ).toHaveAttribute("aria-selected", "true");
    await page.keyboard.press("Enter");
    await expect(async () => {
      const [job] = await rest<
        {
          state: string;
          error_count: number;
          analysis_stop_at: string | null;
        }[]
      >(
        page,
        `import_job?select=state,error_count,analysis_stop_at&slug=eq.${slug}`
      );
      expect(job.state).toBe("waiting_for_review");
      expect(job.analysis_stop_at).not.toBeNull();
      expect(job.error_count).toBe(0);
    }).toPass({ timeout: 180_000, intervals: [2000] });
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
