import {
  test,
  expect,
  rest,
  openEstablishmentsImport,
  startEstablishmentsJob,
} from "./fixtures";

// 1zpg7g: an import job stops for review when analysis finds warnings or errors, unless the user
// picks otherwise. The Review mode select offers Review if warnings or errors first and has it
// selected, and the job the page creates carries review = if_warnings_or_errors.
test("a new import job reviews if warnings or errors by default", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const comment = `1zpg7g ${e2eMarker}`;
  await openEstablishmentsImport(page, comment);

  const reviewMode = page.locator("#review-mode");
  await expect(reviewMode).toHaveText("Review if warnings or errors");
  await reviewMode.click();
  await expect(page.getByRole("option")).toHaveText([
    "Review if warnings or errors",
    "Review if errors",
    "Always review",
    "Never review",
  ]);
  await page.keyboard.press("Escape");

  const job = await startEstablishmentsJob(page, comment);
  const rows = await rest<{ review: string }[]>(
    page,
    `import_job?select=review&id=eq.${job.id}`
  );
  expect(rows).toEqual([{ review: "if_warnings_or_errors" }]);
});
