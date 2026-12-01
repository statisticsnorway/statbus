import { test, expect, rest, startEstablishmentsJob } from "./fixtures";

// A CSV whose header quotes every column name, as R's write.csv writes it, uploads like an
// unquoted one: the job stages its rows under the columns the names mean (csvHeaderNames).
// Before, the header was split on commas and "name" reached COPY as the column """name""",
// which does not exist, so the upload failed after the page had accepted the file.
test("a CSV with quoted column names uploads its rows", async ({ signedIn: page, e2eMarker }) => {
  const job = await startEstablishmentsJob(page, `quoted header ${e2eMarker}`);
  try {
    const csv =
      '"name","tax_ident","legal_unit_tax_ident","primary_activity_category_code"\n' +
      '"Quoted Header Shop","q1","q1-lu","47.111"\n' +
      '"Quoted Header Cafe","q2","q2-lu","56.101"\n';
    await page.locator('input[type="file"]').setInputFiles({
      name: "quoted-header.csv",
      mimeType: "text/csv",
      buffer: Buffer.from(csv, "utf-8"),
    });
    await page.getByRole("button", { name: /^Upload/ }).click();
    await expect(page.getByText(/Error uploading file/)).toHaveCount(0, { timeout: 30_000 });
    // The rows are staged: the job leaves waiting_for_upload (the upload's COPY committed).
    await expect
      .poll(async () => (await rest<{ state: string }[]>(page, `import_job?select=state&id=eq.${job.id}`))[0]?.state, {
        timeout: 60_000,
      })
      .not.toBe("waiting_for_upload");
    const stated = await rest<{ upload_columns: string[] }[]>(page, `import_job?select=upload_columns&id=eq.${job.id}`);
    expect(stated[0].upload_columns).toEqual(["name", "tax_ident", "legal_unit_tax_ident", "primary_activity_category_code"]);
  } finally {
    await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  }
});
