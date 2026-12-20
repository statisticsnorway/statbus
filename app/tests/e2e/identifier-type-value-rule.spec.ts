import { test, expect, rest } from "./fixtures";

/**
 * mfsh20: an identifier type's value rule is written through simple forms or as a custom
 * expression, and the page's tester shows the database's own decision for each sample
 * (public.ident_check_test, the rule definition import analysis uses). The test makes its own
 * regular identifier type, with no stored values, and deletes it after, so the other tests see
 * only the types they expect.
 */
test("the value rule is written as a simple form, recognised again, and tested by the database", async ({
  signedIn: page,
}) => {
  const code = `e2e_rule_ident_${Date.now()}`;
  const created = await page.request.post("/rest/external_ident_type", {
    headers: { Prefer: "return=representation" },
    data: {
      code,
      name: "E2E rule identifier",
      shape: "regular",
      priority: 901,
      enabled: true,
    },
  });
  expect(created.ok(), await created.text()).toBeTruthy();
  const [identType] = (await created.json()) as { id: number }[];

  const setRule = (expression: string) =>
    page.request.post("/rest/rpc/external_ident_type_rule_apply", {
      data: {
        type_code: code,
        value_expression: expression,
        rule_message: "",
        check_function: "",
        confirmed_count: 0,
      },
    });
  const databaseDecides = async (
    expression: string,
    samples: string[],
    checkFunction = ""
  ) => {
    const response = await page.request.post("/rest/rpc/ident_check_test", {
      data: {
        type_code: code,
        value_expression: expression,
        rule_message: "",
        check_function: checkFunction,
        samples,
      },
    });
    expect(response.ok()).toBe(true);
    return (await response.json()) as {
      sample: string;
      error: string | null;
    }[];
  };
  const openEditor = async () => {
    await page.goto("/admin/external-idents");
    await page
      .getByRole("row", { name: new RegExp(code) })
      .getByRole("button")
      .first()
      .click();
    return page.getByTestId("value-rule-editor");
  };
  const expectTesterShows = async (
    expression: string,
    samples: string[],
    checkFunction = ""
  ) => {
    const editor = page.getByTestId("value-rule-editor");
    await editor
      .getByLabel("Test values, one per line")
      .fill(samples.join("\n"));
    for (const { sample, error } of await databaseDecides(
      expression,
      samples,
      checkFunction
    )) {
      // The message is short; its explanation is behind an (i) (07z9tt).
      await expect(editor.locator(`[data-sample="${sample}"]`)).toHaveText(
        error === null ? `${sample} passes` : `${sample} fails: ${error}`
      );
    }
  };

  try {
    await setRule("");
    let editor = await openEditor();
    await editor.getByRole("switch", { name: "Check values" }).click();

    await editor.getByLabel("Digits, exactly").click();
    await editor.getByLabel("Number of digits").fill("9");
    await expect(editor.getByTestId("rule-expression")).toHaveText(
      "^[0-9]{9}$"
    );
    await expectTesterShows("^[0-9]{9}$", ["123456785", "12345", "12345678X"]);

    await editor.getByLabel("Custom expression").click();
    await editor.getByLabel("Regular expression").fill("^[A-Z]{2}[0-9]{6}$");
    // The explanation is behind the (?) beside the expression (07z9tt).
    await editor.getByTestId("rule-explanation-trigger").click();
    await expect(page.getByTestId("rule-explanation")).toContainText(
      "one of A-Z, exactly 2 times"
    );
    await page.keyboard.press("Escape");
    await expectTesterShows("^[A-Z]{2}[0-9]{6}$", ["AB123456", "ab123456"]);

    await editor.getByLabel("Regular expression").fill("^[[:digit:]]{9}$");
    await editor.getByTestId("rule-explanation-trigger").click();
    await expect(page.getByTestId("rule-explanation")).toContainText(
      "cannot explain this part"
    );
    await page.keyboard.press("Escape");
    await expectTesterShows("^[[:digit:]]{9}$", ["123456789", "12345678"]);

    await editor.getByLabel("Regular expression").fill("");
    await editor
      .getByLabel("Check function")
      .selectOption("ident_check.mod11_weights_2_7");
    await expect(
      editor.getByTestId("check-function-description")
    ).toContainText("Norwegian organisation number");
    await expectTesterShows(
      "",
      ["123456785", "123456789"],
      "ident_check.mod11_weights_2_7"
    );
    await editor.getByLabel("Check function").selectOption("");

    await editor.getByLabel("Digits, from").click();
    await editor.getByLabel("Fewest digits").fill("5");
    await editor.getByLabel("Most digits").fill("9");
    await editor
      .getByRole("button", { name: "Check stored values against this rule" })
      .click();
    await expect(editor.getByTestId("rule-preview")).toHaveText(
      "Every stored value passes this rule."
    );
    // Save is the one commit point (07z9tt): with every stored value passing, it saves at once.
    await page.getByRole("button", { name: "Save changes" }).click();
    await expect(page).toHaveURL(/\/admin\/external-idents$/);
    await expect(
      page.getByRole("row", { name: new RegExp(code) })
    ).toContainText("Digits, 5 to 9");
    editor = await openEditor();
    await expect(editor.getByTestId("rule-summary")).toHaveText(
      "Digits, 5 to 9"
    );
    await editor.getByRole("button", { name: "Edit rule" }).click();
    await expect(editor.getByLabel("Digits, from")).toBeChecked();
    await expect(editor.getByLabel("Fewest digits")).toHaveValue("5");
    await expect(editor.getByLabel("Most digits")).toHaveValue("9");
  } finally {
    const removed = await page.request.delete(
      `/rest/external_ident_type?id=eq.${identType.id}`
    );
    expect(removed.ok(), await removed.text()).toBeTruthy();
  }
});
