import { execSync } from "node:child_process";
import { test, expect, rest } from "./fixtures";

/**
 * mfsh20: an identifier type's value rule is written through simple forms or as a custom
 * expression, and the page's tester shows the database's own decision for each sample
 * (public.external_ident_type_rule_test, the function import analysis uses). It runs on a regular
 * identifier type with code e2e_rule_ident and no stored values, made here through ./sb psql in the
 * checkout the app runs from when the instance lacks it, and removed afterwards; the test leaves it
 * without a rule.
 */
const psql = (sql: string) =>
  execSync("cd .. && ./sb psql -At -v ON_ERROR_STOP=1", {
    input: sql,
    encoding: "utf8",
  }).trim();
let madeType = false;
test.beforeAll(() => {
  madeType =
    psql(
      "INSERT INTO public.external_ident_type (code, name) VALUES ('e2e_rule_ident', 'E2E rule ident') ON CONFLICT (code) DO NOTHING RETURNING id;"
    ) !== "";
});
test.afterAll(() => {
  if (madeType)
    psql(
      "DELETE FROM public.external_ident_type WHERE code = 'e2e_rule_ident';"
    );
});

test("the value rule is written as a simple form, recognised again, and tested by the database", async ({
  signedIn: page,
}) => {
  const [identType] = await rest<
    { id: number; value_expression: string | null }[]
  >(
    page,
    "external_ident_type?code=eq.e2e_rule_ident&select=id,value_expression"
  );
  expect(identType, "a regular identifier type e2e_rule_ident").toBeDefined();

  const setRule = (expression: string) =>
    page.request.post("/rest/rpc/external_ident_type_rule_apply", {
      data: {
        type_code: "e2e_rule_ident",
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
        type_code: "e2e_rule_ident",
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
      .getByRole("row", { name: /e2e_rule_ident/ })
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
    await expect(editor.getByTestId("rule-explanation")).toContainText(
      "one of A-Z, exactly 2 times"
    );
    await expectTesterShows("^[A-Z]{2}[0-9]{6}$", ["AB123456", "ab123456"]);

    await editor.getByLabel("Regular expression").fill("^[[:digit:]]{9}$");
    await expect(editor.getByTestId("rule-explanation")).toContainText(
      "cannot explain this part"
    );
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
    await editor.getByRole("button", { name: "Apply rule" }).click();
    await expect(editor.getByRole("status")).toHaveText("Rule applied.");

    await page.keyboard.press("Escape");
    await expect(
      page.getByRole("row", { name: /e2e_rule_ident/ })
    ).toContainText("^[0-9]{5,9}$");
    editor = await openEditor();
    await expect(editor.getByTestId("rule-summary")).toHaveText(
      "Digits, 5 to 9"
    );
    await editor.getByRole("button", { name: "Edit rule" }).click();
    await expect(editor.getByLabel("Digits, from")).toBeChecked();
    await expect(editor.getByLabel("Fewest digits")).toHaveValue("5");
    await expect(editor.getByLabel("Most digits")).toHaveValue("9");
  } finally {
    await setRule(identType.value_expression ?? "");
  }
});
