import { test, expect } from "./fixtures";

// xhwh8r (owner 2026-11-29 22:49): a tab that gets focus on a later day reads its frames again
// when it shows the live or previous frame; on a fixed frame, or the same day, it reads nothing.
async function framesReadsOnFocus(page: import("@playwright/test").Page) {
  let reads = 0;
  page.on("request", (r) => {
    if (r.url().includes("/rest/time_frame")) reads++;
  });
  await page.evaluate(() => {
    window.dispatchEvent(new Event("focus"));
  });
  await page.waitForTimeout(1500);
  return reads;
}

for (const [ident, expected] of [
  ["live", 1],
  ["prev", 1],
  ["y_2025", 0],
] as const) {
  test(`on the ${ident} frame a focus on a later day reads the frames ${expected} time(s)`, async ({
    signedIn: page,
  }) => {
    await page.clock.install({ time: new Date() });
    await page.goto("/search");
    await page.evaluate(
      (id) => sessionStorage.setItem("timeFrameIdent", JSON.stringify(id)),
      ident
    );
    await page.reload();
    await expect(
      page.locator(`[data-time-frame-ident="${ident}"]`)
    ).toBeVisible();
    expect(await framesReadsOnFocus(page)).toBe(0); // the same day
    await page.clock.fastForward("24:00:00");
    expect(await framesReadsOnFocus(page)).toBe(expected);
  });
}
