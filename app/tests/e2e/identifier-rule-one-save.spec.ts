import { test, expect, rest } from "./fixtures";

/**
 * 07z9tt: an identifier type has its own page (/admin/external-idents/<code>) where its rule is
 * saved by Save, the one commit point. When stored values fail the rule, Save first shows how many
 * and becomes "Save rule and exempt N values", which sets the rule and exempts them in one
 * transaction (public.external_ident_type_save). A custom expression's plain-words explanation is
 * behind a (?). The list shows the rule's one-line summary. A refused value gives a short message,
 * its explanation behind an (i). The unit page marks an exempt value with its reason, who and when,
 * linking to the type's exemptions page filtered to that value. That page counts, searches and
 * pages from the database; Add exemption takes a value the rule refuses with a reason; Remove is
 * refused at once while a unit stores the value, naming it, and otherwise asks, then removes.
 * An import cell refused by the rule offers an admin "Exempt this value".
 *
 * The test makes its own identifier type for the run and deletes it after: a type saved by an
 * admin is known to the next form edit at once.
 */
test("a rule saves with its exemptions in one step, and an exemption shows where it applies", async ({
  signedIn: page,
}) => {
  test.setTimeout(240_000);
  const code = `e2e_07z9tt_${Date.now()}`;
  const [unit] = await rest<{ legal_unit_id: number }[]>(
    page,
    "external_ident?select=legal_unit_id&legal_unit_id=not.is.null&limit=1"
  );
  expect(unit, "a legal unit to hold the value").toBeDefined();

  const reset = async (typeId: number) => {
    const values = await page.request.delete(
      `/rest/external_ident?type_id=eq.${typeId}`
    );
    expect(values.ok(), await values.text()).toBeTruthy();
    const exemptions = await page.request.delete(
      `/rest/external_ident_exemption?type_id=eq.${typeId}`
    );
    expect(exemptions.ok(), await exemptions.text()).toBeTruthy();
    const rule = await page.request.patch(
      `/rest/external_ident_type?id=eq.${typeId}`,
      {
        data: {
          value_expression: null,
          check_function: null,
          rule_message: null,
        },
      }
    );
    expect(rule.ok(), await rule.text()).toBeTruthy();
  };
  const created = await page.request.post("/rest/external_ident_type", {
    headers: { Prefer: "return=representation" },
    data: {
      code,
      name: "E2E register number",
      shape: "regular",
      priority: 900,
      enabled: true,
    },
  });
  expect(created.ok(), await created.text()).toBeTruthy();
  const [identType] = (await created.json()) as { id: number }[];
  const held = await page.request.post("/rest/external_ident", {
    data: {
      type_id: identType.id,
      shape: "regular",
      ident: "45901",
      legal_unit_id: unit.legal_unit_id,
    },
  });
  expect(held.ok(), await held.text()).toBeTruthy();

  try {
    await page.goto("/admin/external-idents");
    const row = page.getByRole("row", { name: new RegExp(code) });
    await row.getByRole("button").first().click();
    await expect(page).toHaveURL(new RegExp(`/admin/external-idents/${code}$`));
    const editor = page.getByTestId("value-rule-editor");
    await editor.getByRole("switch", { name: "Check values" }).click();

    // 11: a custom expression's explanation is behind the (?), not under the expression.
    await editor.getByLabel("Custom expression").click();
    await editor.getByLabel("Regular expression").fill("^[A-Z]{2}[0-9]{6}$");
    await expect(page.getByTestId("rule-explanation")).toHaveCount(0);
    await editor.getByTestId("rule-explanation-trigger").click();
    await expect(page.getByTestId("rule-explanation")).toContainText(
      "one of A-Z, exactly 2 times"
    );
    await page.keyboard.press("Escape");

    await editor.getByLabel("Digits, exactly").click();
    await editor.getByLabel("Number of digits").fill("9");
    await editor
      .getByLabel("Check function")
      .selectOption("ident_check.mod11_weights_2_7");

    // 4: the tester's refusal is short; the explanation is behind the (i).
    await editor.getByLabel("Test values, one per line").fill("123456789");
    const refusal = editor.locator('[data-sample="123456789"]');
    await expect(refusal).toHaveText(
      "123456789 fails: Not a valid E2E register number: the check digit is wrong"
    );
    await refusal.getByTestId("message-details-trigger").click();
    await expect(page.getByTestId("message-details")).toContainText(
      "It is checked by ident_check.mod11_weights_2_7: Mod 11 with weights 2 to 7"
    );
    await page.keyboard.press("Escape");

    // 3: Save first shows the stored values that fail, then saves the rule with their exemption.
    // Check stored values only previews; the type is unchanged until Save.
    await editor
      .getByRole("button", { name: "Check stored values against this rule" })
      .click();
    await expect(editor.getByTestId("rule-preview")).toHaveText(
      "1 stored values fail this rule. Save exempts all 1."
    );
    expect(
      (
        await rest<{ value_expression: string | null }[]>(
          page,
          `external_ident_type?code=eq.${code}&select=value_expression`
        )
      )[0].value_expression
    ).toBeNull();
    await page
      .getByRole("button", { name: "Save rule and exempt 1 values" })
      .click();
    await expect(page).toHaveURL(/\/admin\/external-idents$/);
    const [saved] = await rest<
      { value_expression: string; check_function: string }[]
    >(
      page,
      `external_ident_type?code=eq.${code}&select=value_expression,check_function`
    );
    expect(saved).toEqual({
      value_expression: "^[0-9]{9}$",
      check_function: "ident_check.mod11_weights_2_7",
    });

    // 7: the list shows the rule's one-line summary.
    await expect(row.getByTestId("value-rule-summary")).toHaveText(
      "Digits, exactly 9 · mod11_weights_2_7"
    );

    // 5: the unit page marks the exempt value, with reason, who and when.
    await page.goto(`/legal-units/${unit.legal_unit_id}`);
    const field = page
      .locator("form")
      .filter({ has: page.locator(`input[name="${code}"]`) });
    const mark = field.getByTestId("exempt-mark");
    await expect(mark).toHaveText("exempt");
    await mark.hover();
    await expect(page.getByTestId("exempt-mark-details")).toContainText(
      "present before the rule of"
    );
    await expect(page.getByTestId("exempt-mark-details")).toContainText(
      "Recorded by"
    );

    // 4: a refused form edit names the identifier once, its explanation behind the (i).
    await field.getByRole("button").first().click();
    await field.locator(`input[name="${code}"]`).fill("123456789");
    await field.getByRole("button", { name: "Save" }).click();
    const toast = page
      .getByRole("region", { name: /Notifications/ })
      .locator("li")
      .first();
    await expect(toast).toContainText(
      "Not a valid E2E register number: the check digit is wrong"
    );
    await expect(toast).not.toContainText(`${code}:`);
    await toast.getByTestId("message-details-trigger").click();
    await expect(page.getByTestId("message-details")).toContainText(
      "A value must match the regular expression ^[0-9]{9}$."
    );
    await page.keyboard.press("Escape");
    await expect(field.locator(`input[name="${code}"]`)).toHaveValue("45901");

    // 14: the mark opens the exemptions page filtered to the value. Remove is refused at once,
    // beside it, while the unit holds it, naming the unit.
    await mark.click();
    await expect(page).toHaveURL(
      new RegExp(`/admin/external-idents/${code}/exemptions\\?search=45901`)
    );
    await expect(page.getByTestId("exemption-count")).toHaveText(
      "1–1 of 1 exemptions"
    );
    const exemption = page.locator('[data-exemption="45901"]');
    await expect(exemption).toContainText("present before the rule of");
    await exemption.getByRole("button", { name: "Remove" }).click();
    await expect(exemption.getByRole("alert")).toContainText(
      `E2E register number 45901 is still stored on legal unit ${unit.legal_unit_id}`
    );

    // Add exemption: a value the rule refuses, with its reason, ahead of an import. A value that
    // passes, or one already exempt, is refused in short words. Its fields open from [Add] at the
    // end of the search row.
    await expect(page.getByTestId("add-exemption")).toHaveCount(0);
    await page.getByRole("button", { name: "Add", exact: true }).click();
    const add = page.getByTestId("add-exemption");
    await add.getByLabel("Value").fill("123456785");
    await add.getByLabel("Reason").fill("Not needed");
    await add.getByRole("button", { name: "Add exemption" }).click();
    await expect(add.getByRole("alert")).toHaveText(
      "Passes the rule; no exemption needed"
    );
    await add.getByLabel("Value").fill("45901");
    await add.getByLabel("Reason").fill("Again");
    await add.getByRole("button", { name: "Add exemption" }).click();
    await expect(add.getByRole("alert")).toHaveText("45901 is already exempt");
    await add.getByLabel("Value").fill("45902");
    await add.getByLabel("Reason").fill("Old register number, still in use");
    await add.getByRole("button", { name: "Add exemption" }).click();
    await expect(page.locator('[data-exemption="45902"]')).toContainText(
      "Old register number, still in use"
    );
    await page.getByLabel("Search by value").fill("");
    await expect(page.getByTestId("exemption-count")).toHaveText(
      "1–2 of 2 exemptions"
    );

    // Once the unit's value is corrected, Remove asks, and Remove again removes it.
    const corrected = await page.request.patch(
      `/rest/external_ident?type_id=eq.${identType.id}&ident=eq.45901`,
      { data: { ident: "123456785" } }
    );
    expect(corrected.ok(), await corrected.text()).toBeTruthy();
    await page.reload();
    const again = page.locator('[data-exemption="45901"]');
    await again.getByRole("button", { name: "Remove" }).click();
    await expect(again).toContainText("Remove 45901?");
    await again.getByRole("button", { name: "Keep" }).click();
    await again.getByRole("button", { name: "Remove" }).click();
    await again.getByRole("button", { name: "Remove" }).click();
    await expect(page.getByTestId("exemption-count")).toHaveText(
      "No exemptions match"
    );
    await page.getByLabel("Search by value").fill("");
    await expect(page.getByTestId("exemption-count")).toHaveText(
      "1–1 of 1 exemptions"
    );
    expect(
      await rest<{ ident: string }[]>(
        page,
        `external_ident_exemption?type_id=eq.${identType.id}&select=ident`
      )
    ).toEqual([{ ident: "45902" }]);
  } finally {
    await reset(identType.id);
    const removed = await page.request.delete(
      `/rest/external_ident_type?id=eq.${identType.id}`
    );
    expect(removed.ok(), await removed.text()).toBeTruthy();
  }
});
