import { test, expect, rest } from "./fixtures";

/**
 * 07z9tt: an identifier type's rule is saved by the dialog's Save, the one commit point. When
 * stored values fail the rule, Save first shows them and becomes "Save rule and exempt N values",
 * which sets the rule and exempts them in one transaction (public.external_ident_type_save). The
 * list shows the rule's one-line summary. A refused value gives a short message, its explanation
 * behind an (i). The unit page marks an exempt value with its reason, who and when, linking to the
 * type's exemption list, where the exemption is removable once no unit stores the value.
 *
 * The test uses its own identifier type (e2e_07z9tt), made on its first run and kept: the server
 * caches the identifier types (BaseDataStore), so a type made anew on each run would not be known
 * to a form edit. Each run starts it without a rule, a value or an exemption, and ends it so.
 */
test("a rule saves with its exemptions in one step, and an exemption shows where it applies", async ({
  signedIn: page,
}) => {
  test.setTimeout(240_000);
  const code = "e2e_07z9tt";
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
  let [identType] = await rest<{ id: number }[]>(
    page,
    `external_ident_type?code=eq.${code}&select=id`
  );
  if (!identType) {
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
    [identType] = (await created.json()) as { id: number }[];
  }
  await reset(identType.id);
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
    const dialog = page.getByRole("dialog");
    const editor = dialog.getByTestId("value-rule-editor");
    await editor.getByRole("switch", { name: "Check values" }).click();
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
    await expect(editor.getByTestId("rule-preview")).toContainText(
      "1 stored values fail this rule. Saving exempts them"
    );
    expect(
      (
        await rest<{ value_expression: string | null }[]>(
          page,
          `external_ident_type?code=eq.${code}&select=value_expression`
        )
      )[0].value_expression
    ).toBeNull();
    await expect(dialog.getByRole("button", { name: /^Apply/ })).toHaveCount(0);
    await dialog
      .getByRole("button", { name: "Save rule and exempt 1 values" })
      .click();
    await expect(dialog).toBeHidden();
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

    // 5: the unit page marks the exempt value, with reason, who and when, linking to the list.
    await page.goto(`/legal-units/${unit.legal_unit_id}`);
    const mark = page.getByTestId("exempt-mark");
    await expect(mark).toHaveText("exempt");
    await mark.hover();
    await expect(page.getByTestId("exempt-mark-details").first()).toContainText(
      "present before the rule of"
    );
    await expect(page.getByTestId("exempt-mark-details").first()).toContainText(
      "Recorded by"
    );

    // 4: a refused form edit names the identifier once, its explanation behind the (i).
    const field = page
      .locator("form")
      .filter({ has: page.locator(`input[name="${code}"]`) });
    await field.getByRole("button").first().click();
    await field.locator(`input[name="${code}"]`).fill("123456789");
    await field.getByRole("button", { name: "Save" }).click();
    const toast = page
      .locator("ol li")
      .filter({ hasText: "Not a valid" })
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
    // Escape closed the (i) and left the edit; the stored value is unchanged.
    await expect(field.locator(`input[name="${code}"]`)).toHaveValue("45901");

    // 6: the exemption list refuses Remove while the unit holds the value, naming the unit.
    await mark.click();
    await expect(page).toHaveURL(new RegExp(`exemptions=${code}`));
    const exemption = page.locator('[data-exemption="45901"]');
    await expect(exemption).toContainText("present before the rule of");
    await exemption.getByRole("button", { name: "Remove" }).click();
    await expect(
      page.getByTestId("rule-exemptions").getByRole("alert")
    ).toContainText(
      `E2E register number 45901 is still stored on legal unit ${unit.legal_unit_id}`
    );
    await expect(exemption).toBeVisible();
  } finally {
    await reset(identType.id);
  }
});
