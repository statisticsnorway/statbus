import { test, expect, rest } from "./fixtures";

/**
 * 07z9tt: an identifier type's rule is saved by the dialog's Save, the one commit point. When
 * stored values fail the rule, Save first shows them and becomes "Save rule and exempt N values",
 * which sets the rule and exempts them in one transaction (public.external_ident_type_save). The
 * list shows the rule's one-line summary. A refused value gives a short message, its explanation
 * behind an (i). The unit page marks an exempt value with its reason, who and when, linking to the
 * type's exemption list. There Remove marks an exemption for removal, refused at once beside the
 * value while a unit stores it, and Save removes the marked ones with the rest in one transaction.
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
    // Escape closed the (i) and left the edit; the stored value is unchanged.
    await expect(field.locator(`input[name="${code}"]`)).toHaveValue("45901");

    // 6: Remove is refused at once, beside the value, while the unit holds it, naming the unit;
    // the refused value is not marked.
    await mark.click();
    await expect(page).toHaveURL(new RegExp(`exemptions=${code}`));
    const exemption = page.locator('[data-exemption="45901"]');
    await expect(exemption).toContainText("present before the rule of");
    await exemption.getByRole("button", { name: "Remove" }).click();
    await expect(exemption.getByRole("alert")).toContainText(
      `E2E register number 45901 is still stored on legal unit ${unit.legal_unit_id}`
    );
    await expect(exemption).not.toContainText("will be removed");
    await page
      .getByRole("dialog")
      .getByRole("button", { name: "Cancel" })
      .click();

    // Once the unit's value is corrected, Remove marks the exemption and Undo unmarks it; nothing
    // is written until Save, which names the removal; Cancel would discard it.
    const corrected = await page.request.patch(
      `/rest/external_ident?type_id=eq.${identType.id}&ident=eq.45901`,
      { data: { ident: "123456785" } }
    );
    expect(corrected.ok(), await corrected.text()).toBeTruthy();
    await page.goto(`/admin/external-idents?exemptions=${code}`);
    const reopened = page.getByRole("dialog");
    const marked = reopened.locator('[data-exemption="45901"]');
    await marked.getByRole("button", { name: "Remove" }).click();
    await expect(marked).toContainText("will be removed");
    await marked.getByRole("button", { name: "Undo" }).click();
    await expect(marked).not.toContainText("will be removed");
    await expect(
      reopened.getByRole("button", { name: "Save changes" })
    ).toBeVisible();
    await marked.getByRole("button", { name: "Remove" }).click();
    expect(
      await rest<unknown[]>(
        page,
        `external_ident_exemption?type_id=eq.${identType.id}&select=id`
      )
    ).toHaveLength(1);
    await reopened
      .getByRole("button", { name: "Save and remove 1 exemption" })
      .click();
    await expect(reopened).toBeHidden();
    expect(
      await rest<unknown[]>(
        page,
        `external_ident_exemption?type_id=eq.${identType.id}&select=id`
      )
    ).toHaveLength(0);
  } finally {
    await reset(identType.id);
    const removed = await page.request.delete(
      `/rest/external_ident_type?id=eq.${identType.id}`
    );
    expect(removed.ok(), await removed.text()).toBeTruthy();
  }
});
