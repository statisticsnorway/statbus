import { test, expect, rest } from "./fixtures";

// x9v924: one press of "Continue to Upload" creates one import job. Two click events dispatched in
// the same task (the Firefox automation's click did this on 2026-11-28: jobs 16/17 and 18/19, 3 and
// 180 µs apart) both reached createJob, because React disables the button only when it flushes the
// first click's update, after the task. A person's double-click spans two tasks and is already safe.
test("two clicks in one task on Continue create one import job and open its upload page", async ({ signedIn: page }) => {
  const before = await rest<{ id: number }[]>(page, "import_job?select=id&order=id.desc&limit=1");
  const lastId = before[0]?.id ?? 0;

  await page.goto("/import/establishments");
  const comment = `x9v924 e2e ${Date.now()}`;
  const commentField = page.locator("#import-establishments-comment");
  // The form is live once a typed comment stays (the page has hydrated and holds its state).
  await expect(async () => {
    await commentField.fill(comment);
    await expect(commentField).toHaveValue(comment, { timeout: 1000 });
  }).toPass();
  await page.waitForLoadState("networkidle");
  const button = page.getByRole("button", { name: "Continue to Upload Establishments" });
  await expect(button).toBeEnabled();
  const posts: string[] = [];
  page.on("request", (request) => {
    if (request.method() === "POST" && request.url().includes("/rest/import_job")) posts.push(request.url());
  });
  await button.evaluate((element: HTMLButtonElement) => {
    element.click();
    element.click();
  });

  await page.waitForURL(/\/import\/establishments\/upload\/import_job_\d+/);
  expect(posts).toHaveLength(1);
  const created = await rest<{ id: number; slug: string }[]>(
    page,
    `import_job?select=id,slug&id=gt.${lastId}&edit_comment=eq.${encodeURIComponent(comment)}`
  );
  expect(created).toHaveLength(1);
  expect(page.url()).toContain(`/upload/${created[0].slug}`);

  // Leave nothing behind: the job is deleted as the same user.
  const removed = await page.request.delete(`/rest/import_job?id=eq.${created[0].id}`);
  expect(removed.ok()).toBeTruthy();
});
