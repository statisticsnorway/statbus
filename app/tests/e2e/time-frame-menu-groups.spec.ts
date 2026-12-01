import { test, expect, rest, openEstablishmentsImport } from "./fixtures";
import type { Locator, Page } from "@playwright/test";

type Frame = { ident: string; name: string; group: string; group_explanation: string; equals_frame_ident: string | null; year: number };

// gt3ag0 (owner 2026-12-01): frames are listed under public.time_frame's group, Relative frames
// (Live frame, Previous frame) then Fixed frames (Fixed frame (YYYY)), each heading with an (i)
// showing the group's group_explanation. The menu leaves out a fixed frame equal to a relative
// frame; import pages list every frame.
async function framesFromView(page: Page) {
  const frames = await rest<Frame[]>(page, "time_frame?select=ident,name,group,group_explanation,equals_frame_ident,year");
  const live = frames.find((f) => f.ident === "live")!;
  expect(frames.map((f) => [f.ident, f.name, f.group])).toEqual([
    ["live", `Live frame (${live.year})`, "Relative frames"],
    ["prev", `Previous frame (${live.year - 1})`, "Relative frames"],
    ...frames.filter((f) => f.ident.startsWith("y_")).map((f) => [f.ident, `Fixed frame (${f.year})`, "Fixed frames"]),
  ]);
  return frames;
}

async function expectGroups(page: Page, list: Locator, frames: Frame[]) {
  const groups = [...new Set(frames.map((f) => f.group))];
  const headings = list.locator("[data-time-frame-info]");
  await expect(headings).toHaveCount(groups.length);
  for (const [i, group] of groups.entries()) {
    await expect(headings.nth(i)).toHaveAttribute("data-time-frame-info", group);
  }
  for (const f of frames) await expect(list.getByText(f.name, { exact: false }).first()).toBeVisible();
  for (const group of groups) {
    const explanation = frames.find((f) => f.group === group)!.group_explanation;
    await list.locator(`[data-time-frame-info="${group}"]`).click();
    await expect(page.locator("[data-radix-popper-content-wrapper]").getByText(explanation)).toBeVisible();
    await page.keyboard.press("Escape");
  }
}

test("the frame menu lists the view's groups with their (i), leaving out a fixed frame equal to a relative one", async ({
  signedIn: page,
}) => {
  const frames = await framesFromView(page);
  await page.goto("/search");
  await page.locator("[data-time-frame-ident]").click();
  await expectGroups(page, page.locator("[cmdk-list]"), frames.filter((f) => !f.equals_frame_ident));
});

test("the import page's frame menu lists every frame under the view's groups with their (i)", async ({
  signedIn: page,
  e2eMarker,
}) => {
  const frames = await framesFromView(page);
  expect(new Set(frames.map((f) => f.group))).toEqual(new Set(["Relative frames", "Fixed frames"]));
  await openEstablishmentsImport(page, `gt3ag0 ${e2eMarker}`);
  await page.locator("#import-establishments-frame").click();
  await expectGroups(page, page.getByRole("listbox"), frames);
});
