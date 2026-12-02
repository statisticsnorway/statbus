import { test, expect, rest } from "./fixtures";

// batabk (owner 2026-12-02): a unit's Statistical variables page shows under each own value its Σ
// total, the line the Links tree shows, with max(own, establishments) only when max applies. The
// unit is a legal unit with an establishment whose employees (a max variable) are counted.
test("a legal unit's and its enterprise's Statistical variables show the Σ line the Links tree shows", async ({
  signedIn: page,
}) => {
  const [lu] = await rest<
    { unit_id: number; enterprise_id: number; employees: number }[]
  >(
    page,
    "statistical_unit?select=unit_id,employees:stats_summary->employees->sum,enterprise_id:related_enterprise_ids->0" +
      "&unit_type=eq.legal_unit&included_establishment_count=gt.0&stats->employees=not.is.null&limit=1"
  );
  expect(lu).toBeDefined();
  await page.goto(`/legal-units/${lu.unit_id}/statistical-variables`);
  const employees = page.locator(
    '[data-stat-variable="employees"] [data-total-formula]'
  );
  await expect(employees).toContainText(String(lu.employees));
  await expect(employees).toHaveAttribute("data-total-formula", /^max\(/);
  await employees
    .getByRole("button", { name: "How this Employees total is made" })
    .click();
  await expect(
    page.getByText("Employees: Σ = max(legal unit, Σ establishments)")
  ).toBeVisible();
  await page.screenshot({
    path: `../tmp/batabk-lu-${test.info().project.name}.png`,
  });

  await page.goto(`/enterprises/${lu.enterprise_id}/statistical-variables`);
  const entEmployees = page.locator(
    '[data-stat-variable="employees"] [data-total-formula]'
  );
  await expect(entEmployees).toContainText("Σ");
  await entEmployees
    .getByRole("button", { name: "How this Employees total is made" })
    .click();
  await expect(page.getByText("Employees: Σ = Σ legal units")).toBeVisible();
  await page.screenshot({
    path: `../tmp/batabk-ent-${test.info().project.name}.png`,
  });
});
