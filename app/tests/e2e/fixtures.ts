import { readFileSync } from "node:fs";
import { test as base, expect, type Page } from "@playwright/test";

/**
 * A page signed in as the e2e admin. The account is created once per slot with
 * public.user_create (see tests/e2e/README.md); its password is read from E2E_PASSWORD_FILE so no
 * secret lives in the repository. Import jobs whose comment carries this test's marker (e2eMarker)
 * are ended after the test, passed or failed (endImportJobs).
 */
export const test = base.extend<{ signedIn: Page; e2eMarker: string }>({
  e2eMarker: async ({}, provide, testInfo) => {
    await provide(`e2e ${testInfo.testId} ${Date.now()}`);
  },
  signedIn: async ({ page, e2eMarker }, provide) => {
    // Opts this browser into the app's test hooks (window.__statbusMap in unit-map.tsx), so specs
    // drive the shipped production build as they drive a development slot.
    await page.addInitScript(() =>
      window.localStorage.setItem("statbus.testHooks", "1")
    );
    const email = process.env.E2E_EMAIL ?? "e2e.admin@statbus.org";
    const passwordFile = process.env.E2E_PASSWORD_FILE ?? "../tmp/e2e-admin.pw";
    const password = readFileSync(passwordFile, "utf8").trim();
    await page.goto("/login");
    await page.getByLabel("Email address").fill(email);
    await page.getByLabel("Password").fill(password);
    await page.getByRole("button", { name: "Sign in" }).click();
    await page.waitForURL((url) => !url.pathname.startsWith("/login"));
    await provide(page);
    await endImportJobs(page, e2eMarker);
  },
});

/**
 * Ends the import jobs whose comment carries the marker: a job still under review is rejected
 * first, then every one is deleted. A job in review holds every later job, by design
 * (admin.import_job_process), and only the end of a review re-enqueues the jobs it held
 * (admin.import_job_state_change_after): deleted while in review, it would leave the next test's
 * job waiting.
 */
export async function endImportJobs(page: Page, marker: string) {
  const named = `edit_comment=like.*${encodeURIComponent(marker)}*`;
  const rejected = await page.request.patch(
    `/rest/import_job?${named}&state=eq.waiting_for_review`,
    { data: { state: "rejected" } }
  );
  expect(rejected.ok(), await rejected.text()).toBeTruthy();
  const deleted = await page.request.delete(`/rest/import_job?${named}`);
  expect(deleted.ok(), await deleted.text()).toBeTruthy();
}

export { expect };

/** Rows of a /rest resource, read as the signed-in user. */
export async function rest<T>(page: Page, path: string): Promise<T> {
  const response = await page.request.get(`/rest/${path}`);
  expect(response.ok(), `GET /rest/${path}: ${response.status()}`).toBeTruthy();
  return (await response.json()) as T;
}

/**
 * Opens an import page (Establishments unless another kind is given) with a comment that names the
 * job, once the form is live: the comment stays when typed (the page has hydrated) and the
 * definition and time frame have loaded, which the Continue button shows by being enabled.
 * (Network idle is no signal: the page keeps a server-sent events stream open.)
 */
export async function openImportPage(
  page: Page,
  comment: string,
  kind: ImportKind = ESTABLISHMENTS
) {
  await page.goto(kind.path);
  const commentField = page.locator(`#${kind.idPrefix}-comment`);
  await expect(async () => {
    await commentField.fill(comment);
    await expect(commentField).toHaveValue(comment, { timeout: 1000 });
  }).toPass();
  const button = page.getByRole("button", {
    name: `Continue to Upload ${kind.label}`,
  });
  await expect(button).toBeEnabled();
  return button;
}

/** An import page: its path, the id prefix of its form fields and the unit kind its button names. */
export type ImportKind = { path: string; idPrefix: string; label: string };
export const ESTABLISHMENTS: ImportKind = {
  path: "/import/establishments",
  idPrefix: "import-establishments",
  label: "Establishments",
};
export const LEGAL_UNITS: ImportKind = {
  path: "/import/legal-units",
  idPrefix: "import-legal-units",
  label: "Legal Units",
};
export const UNIT_UPDATES: ImportKind = {
  path: "/import/unit-updates",
  idPrefix: "import-unit-updates",
  label: "Unit Updates",
};

/**
 * Creates an import job named by its comment through the page and opens its upload page. A press
 * while the page is still settling may do nothing; the press is repeated until the job exists, and
 * one press creates one job (x9v924).
 */
export async function startImportJob(
  page: Page,
  comment: string,
  kind: ImportKind = ESTABLISHMENTS
) {
  const button = await openImportPage(page, comment, kind);
  const named = `import_job?select=id,slug&edit_comment=eq.${encodeURIComponent(comment)}`;
  await expect(async () => {
    if ((await rest<unknown[]>(page, named)).length === 0) await button.click();
    await page.waitForURL(/\/upload\/import_job_\d+/, { timeout: 5000 });
  }).toPass({ timeout: 60_000 });
  const jobs = await rest<{ id: number; slug: string }[]>(page, named);
  expect(jobs).toHaveLength(1);
  return jobs[0];
}

/**
 * The smallest region (a path with a level below the top, such as "46.29") holding at least `min`
 * units of the type, read from the instance's own data, so a spec runs on whatever dataset the
 * instance holds. Ties go to the lowest path, so a run picks the same region every time.
 */
export async function regionWithUnits(
  page: Page,
  unitType: "legal_unit" | "enterprise",
  min = 3
): Promise<string> {
  const rows = await rest<{ physical_region_path: string }[]>(
    page,
    `statistical_unit?unit_type=eq.${unitType}&physical_region_path=not.is.null&select=physical_region_path`
  );
  const counts = new Map<string, number>();
  for (const { physical_region_path: path } of rows)
    if (path.includes(".")) counts.set(path, (counts.get(path) ?? 0) + 1);
  const [region] = [...counts]
    .filter(([, n]) => n >= min)
    .sort(([a, n], [b, m]) => n - m || a.localeCompare(b));
  expect(region, `a region with at least ${min} ${unitType} units`).toBeDefined();
  return region[0];
}
