import { execSync } from "node:child_process";
import { test, expect, rest } from "./fixtures";

// gwn5mm: processing that stops in a batch keeps the batches before it imported. The failure is
// stored once on the job (import_job.error.processing_failed); the page says where it stopped, what
// was imported and what was not, and that it is a StatBus fault to report, with its details behind a
// toggle. The rows of the failing batch (batch_seq) open that message from their Row Id; the rows
// get no copy of it. A test-only trigger, made through ./sb psql in the checkout the dev server runs
// from, refuses the contacts of batch 2.

const psql = (sql: string) =>
  execSync("cd .. && ./sb psql -At -v ON_ERROR_STOP=1", {
    input: sql,
    encoding: "utf8",
  });

/** Tax idents that pass the tax_ident rule: 9 digits, the last a Mod 11 check digit. */
function taxIdents(count: number): string[] {
  const out: string[] = [];
  for (let b = 91_000_000 + (Date.now() % 1_000_000) * 8; out.length < count; b++) {
    const digits = String(b);
    const sum = [...digits]
      .reverse()
      .reduce((s, d, i) => s + Number(d) * (2 + (i % 6)), 0);
    const check = (11 - (sum % 11)) % 11;
    if (check !== 10) out.push(`${digits}${check}`);
  }
  return out;
}

test("a processing failure is told once on the job and marks its batch's rows", async ({
  signedIn: page,
  e2eMarker,
}) => {
  test.setTimeout(300_000);
  const tag = `p${Date.now()}`;
  const slug = `import_job_e2e_${tag}`;
  const idents = taxIdents(6);
  const trigger = `e2e_refuse_${tag}`;
  psql(`
    CREATE FUNCTION public.${trigger}() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF NEW.email_address IN ('${tag}-3@example.no', '${tag}-4@example.no') THEN
        RAISE EXCEPTION 'E2E refuses % (batch 2)', NEW.email_address;
      END IF;
      RETURN NEW;
    END $$;
    CREATE TRIGGER ${trigger} BEFORE INSERT ON public.contact
      FOR EACH ROW EXECUTE FUNCTION public.${trigger}();
  `);
  try {
    // Two rows per processing batch: six rows make three batches.
    psql(`
      INSERT INTO public.import_job (slug, definition_id, default_valid_from, default_valid_to, review,
                                     processing_batch_size, user_id, edit_comment)
      SELECT '${slug}', id, '2025-01-01', 'infinity', 'never', 2,
             (SELECT id FROM auth.user WHERE email = 'e2e.admin@statbus.org'), 'gwn5mm failure ${e2eMarker}'
        FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
      SELECT count(*) FROM public.import_job_accept_upload_columns(
          (SELECT id FROM public.import_job WHERE slug = '${slug}'),
          ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_postcode',
                'physical_country_iso_2', 'physical_region_code', 'email_address']);
      INSERT INTO public.${slug}_upload (tax_ident, name, physical_address_part1, physical_postcode,
                                         physical_country_iso_2, physical_region_code, email_address)
      VALUES ${idents
        .map(
          (ident, i) =>
            `('${ident}', 'Unit ${i + 1} ${tag}', 'Storgata ${i + 1}', '0155', 'NO', '0301', '${tag}-${i + 1}@example.no')`
        )
        .join(",\n             ")};
    `);
    await expect(async () => {
      const [j] = await rest<{ state: string }[]>(
        page,
        `import_job?select=state&slug=eq.${slug}`
      );
      expect(j.state).toBe("failed");
    }).toPass({ timeout: 240_000, intervals: [2000] });
  } finally {
    psql(
      `DROP TRIGGER ${trigger} ON public.contact; DROP FUNCTION public.${trigger}();`
    );
  }

  await page.goto(`/import/jobs/${slug}/data`);
  const failed = page.locator("[data-processing-failed]");
  await expect(failed).toContainText(
    "Processing stopped in batch 2 of 3 (rows 3-4), at the contact step. " +
      "Rows 1-2 were imported; rows 3-6 were not. " +
      "This is a fault in StatBus, not in your file: please report it with the details below.",
    { timeout: 30_000 }
  );
  await failed.getByRole("button", { name: "Details", exact: true }).click();
  const details = page.locator("[data-processing-failed-details]");
  await expect(details).toContainText("SQLSTATE");
  await expect(details).toContainText("P0001");
  await expect(details).toContainText(`E2E refuses ${tag}-3@example.no (batch 2)`);
  await expect(details.getByRole("button", { name: /Copy details/ })).toBeVisible();

  // Rows 3-4 (batch 2) open the job's message from their Row Id; rows 1-2 and 5-6 have no mark.
  const rows = page.locator("tbody tr");
  await expect(rows).toHaveCount(6);
  const marks = page.locator("[data-row-processing-failed]");
  await expect(marks).toHaveCount(2);
  await expect(marks.first()).toContainText("3");
  await expect(marks.last()).toContainText("4");
  await marks
    .first()
    .getByRole("button", { name: "Processing stopped in this row's batch" })
    .click();
  await expect(page.getByRole("dialog")).toContainText(
    "Processing stopped in batch 2 of 3 (rows 3-4)"
  );

  // The rows keep their own state and errors: no copy of the failure.
  const [{ data_table_name }] = await rest<{ data_table_name: string }[]>(
    page,
    `import_job?select=data_table_name&slug=eq.${slug}`
  );
  const stored = await rest<{ row_id: number; state: string; errors: object }[]>(
    page,
    `${data_table_name}?select=row_id,state,errors&order=row_id`
  );
  expect(stored.map((r) => [r.row_id, r.state, r.errors])).toEqual([
    [1, "processed", {}],
    [2, "processed", {}],
    [3, "processing", {}],
    [4, "processing", {}],
    [5, "processing", {}],
    [6, "processing", {}],
  ]);
});
