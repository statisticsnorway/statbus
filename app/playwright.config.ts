import { defineConfig, devices } from "@playwright/test";

/**
 * Browser checks of the app (w3ypj2). Specs live in tests/e2e and run against a running StatBus:
 * E2E_BASE_URL (default the local development slot behind its proxy) with a signed-in admin from
 * E2E_EMAIL and E2E_PASSWORD_FILE (tests/e2e/fixtures.ts). Specs assert on data-* attributes and on
 * the rows the app writes, read back through /rest as the same user.
 */
export default defineConfig({
  testDir: "./tests/e2e",
  timeout: 120_000,
  expect: { timeout: 30_000 },
  fullyParallel: false,
  workers: 1,
  reporter: [["list"]],
  use: {
    baseURL: process.env.E2E_BASE_URL ?? "https://local.statbus.org:3011",
    ignoreHTTPSErrors: true,
    trace: "retain-on-failure",
    screenshot: "only-on-failure",
  },
  // E2E_FIREFOX=1 adds Firefox beside Chromium.
  projects: [
    { name: "chromium", use: { ...devices["Desktop Chrome"] } },
    ...(process.env.E2E_FIREFOX
      ? [{ name: "firefox", use: { ...devices["Desktop Firefox"] } }]
      : []),
  ],
});
