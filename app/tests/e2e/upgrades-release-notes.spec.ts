import { test, expect, rest } from "./fixtures";

// h9j48q: on /admin/upgrades every card for a tagged version (release or release
// candidate) shows the words "Release notes", linking to that version's GitHub
// release page, so an operator can read what the version changes.
test("each tagged version's card links its release notes in words", async ({
  signedIn: page,
}) => {
  const tagged = await rest<
    { commit_tags: string[]; commit_version: string }[]
  >(
    page,
    "upgrade?select=commit_tags,commit_version&release_status=neq.commit&state=neq.superseded&limit=5"
  );
  test.skip(
    tagged.length === 0,
    "this slot's upgrade table holds no tagged version"
  );
  await page.goto("/admin/upgrades");
  await page.getByText("History").click();
  const links = page.getByRole("link", { name: "Release notes" });
  await expect(links.first()).toBeVisible({ timeout: 30_000 });
  const hrefs = await links.evaluateAll((as) =>
    as.map((a) => a.getAttribute("href"))
  );
  for (const href of hrefs) {
    expect(href).toMatch(
      /^https:\/\/github\.com\/statisticsnorway\/statbus\/releases\/tag\/v\d{4}\.\d{2}\.\d+(-rc\.\d+)?$/
    );
  }
});
