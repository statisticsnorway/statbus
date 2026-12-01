import { test, expect, rest, startImportJob, LEGAL_UNITS } from "./fixtures";
import { readFileSync } from "fs";
import path from "path";

/**
 * Uploads a CSV through the import page as a person does, and waits until its rows are staged
 * (the job leaves waiting_for_upload, so the upload's COPY committed).
 */
async function uploadThroughThePage(
  page: import("@playwright/test").Page,
  jobId: number,
  name: string,
  csv: Buffer
) {
  await page
    .locator('input[type="file"]')
    .setInputFiles({ name, mimeType: "text/csv", buffer: csv });
  await page.getByRole("button", { name: /^Upload/ }).click();
  await expect(page.getByText(/Error uploading file/)).toHaveCount(0, {
    timeout: 30_000,
  });
  await expect
    .poll(
      async () =>
        (
          await rest<{ state: string }[]>(
            page,
            `import_job?select=state&id=eq.${jobId}`
          )
        )[0]?.state,
      {
        timeout: 60_000,
      }
    )
    .not.toBe("waiting_for_upload");
}

// A CSV whose header quotes every column name, as R's write.csv writes it, uploads like an
// unquoted one: the job stages its rows under the columns the names mean (csvHeaderNames).
// Before, the header was split on commas and "name" reached COPY as the column """name""",
// which does not exist, so the upload failed after the page had accepted the file.
test("a CSV with quoted column names uploads its rows", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const job = await startImportJob(page, `quoted header ${e2eMarker}`);
  try {
    const csv =
      '"name","tax_ident","legal_unit_tax_ident","primary_activity_category_code"\n' +
      '"Quoted Header Shop","q1","q1-lu","47.111"\n' +
      '"Quoted Header Cafe","q2","q2-lu","56.101"\n';
    await uploadThroughThePage(
      page,
      job.id,
      "quoted-header.csv",
      Buffer.from(csv, "utf-8")
    );
    const stated = await rest<{ column_name: string }[]>(
      page,
      `import_job_column?select=column_name&job_id=eq.${job.id}&order=ordinal`
    );
    expect(stated.map((c) => c.column_name)).toEqual([
      "name",
      "tax_ident",
      "legal_unit_tax_ident",
      "primary_activity_category_code",
    ]);
  } finally {
    await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  }
});

// ahv2q2: row N of a job is line N of the file. COPY can store a later line in free space on an
// earlier page, so the upload table's physical order is not the file's; each line is numbered as
// it arrives (the upload table's row_id), and preparing the job copies that number (SQL test 439).
// This file of 3,000 lines of varying length (test/data/439, phone_number = its line) comes out
// of physical order under COPY; through the real upload every line keeps its number. The upload
// table is read rather than the data table: a job prepares only when no other job awaits review.
test("an uploaded file's rows are numbered by their lines", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const job = await startImportJob(
    page,
    `file order ${e2eMarker}`,
    LEGAL_UNITS
  );
  try {
    const file = readFileSync(
      path.join(
        __dirname,
        "../../../test/data/439_rows_numbered_in_file_order.csv"
      )
    );
    await uploadThroughThePage(page, job.id, "file-order.csv", file);
    const [{ upload_table_name }] = await rest<{ upload_table_name: string }[]>(
      page,
      `import_job?select=upload_table_name&id=eq.${job.id}`
    );
    const rows = await rest<{ row_id: number; phone_number: string }[]>(
      page,
      `${upload_table_name}?select=row_id,phone_number&order=row_id`
    );
    expect(rows).toHaveLength(3000);
    expect(rows.filter((r) => r.row_id !== Number(r.phone_number))).toEqual([]);
  } finally {
    await page.request.delete(`/rest/import_job?id=eq.${job.id}`);
  }
});
