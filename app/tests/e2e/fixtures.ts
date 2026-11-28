import { readFileSync } from "node:fs";
import { test as base, expect, type Page } from "@playwright/test";

/**
 * A page signed in as the e2e admin. The account is created once per slot with
 * public.user_create (see tests/e2e/README.md); its password is read from E2E_PASSWORD_FILE so no
 * secret lives in the repository.
 */
export const test = base.extend<{ signedIn: Page }>({
  signedIn: async ({ page }, provide) => {
    const email = process.env.E2E_EMAIL ?? "e2e.admin@statbus.org";
    const passwordFile = process.env.E2E_PASSWORD_FILE ?? "../tmp/e2e-admin.pw";
    const password = readFileSync(passwordFile, "utf8").trim();
    await page.goto("/login");
    await page.getByLabel("Email address").fill(email);
    await page.getByLabel("Password").fill(password);
    await page.getByRole("button", { name: "Sign in" }).click();
    await page.waitForURL((url) => !url.pathname.startsWith("/login"));
    await provide(page);
  },
});

export { expect };

/** Rows of a /rest resource, read as the signed-in user. */
export async function rest<T>(page: Page, path: string): Promise<T> {
  const response = await page.request.get(`/rest/${path}`);
  expect(response.ok(), `GET /rest/${path}: ${response.status()}`).toBeTruthy();
  return (await response.json()) as T;
}
