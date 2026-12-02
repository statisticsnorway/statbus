import { test, expect, rest } from "./fixtures";

// 68sey5: on /admin/upgrades each scheduled upgrade's card names who scheduled
// it beside when, as public.scheduled_by reads it from the upgrade state log.
test("each scheduled upgrade's card names who scheduled it", async ({
  signedIn: page,
}) => {
  const scheduled = await rest<{ id: number; scheduled_by: string | null }[]>(
    page,
    "upgrade?select=id,scheduled_by&scheduled_at=not.is.null&state=eq.completed&order=id.desc&limit=1"
  );
  test.skip(
    scheduled.length === 0,
    "this slot has no completed scheduled upgrade"
  );
  const who = scheduled[0].scheduled_by;
  expect(who).toBeTruthy();
  await page.goto("/admin/upgrades");
  await page.getByText("History").click();
  await expect(
    page
      .getByText(
        new RegExp(`Scheduled: .+ by ${who!.replace(/[.@]/g, "\\$&")}`)
      )
      .first()
  ).toBeVisible({ timeout: 30_000 });
});
