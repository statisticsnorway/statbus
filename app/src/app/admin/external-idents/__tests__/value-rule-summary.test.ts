import {
  checkFunctionOptionLabel,
  checkFunctionUsedBy,
  ruleSummary,
} from "../value-rule";

describe("check function labels", () => {
  it("reads what uses a function from its comment", () => {
    expect(
      checkFunctionUsedBy(
        "Mod 11 with weights 2 to 7: the last digit is a check digit. Used by the Norwegian organisation number (with ^[0-9]{9}$)."
      )
    ).toBe("Norwegian organisation number");
    expect(
      checkFunctionUsedBy(
        "Luhn. Used by payment card numbers and some national identity numbers."
      )
    ).toBe("payment card numbers and some national identity numbers");
    expect(checkFunctionUsedBy("No users named.")).toBeNull();
    expect(checkFunctionUsedBy(null)).toBeNull();
  });

  it("names the option by its algorithm and what uses it", () => {
    expect(
      checkFunctionOptionLabel({
        name: "ident_check.mod97_divisible",
        description:
          "Mod 97. Used by the Moroccan ICE (with ^[0-9]{15}$: 9 digits for the legal unit).",
      })
    ).toBe("mod97_divisible: Moroccan ICE");
    expect(
      checkFunctionOptionLabel({
        name: "ident_check.custom",
        description: null,
      })
    ).toBe("custom");
  });
});

describe("rule summary", () => {
  it("puts the rule and check function on one line", () => {
    expect(
      ruleSummary(
        { kind: "digits_exactly", length: 9 },
        "ident_check.mod11_weights_2_7"
      )
    ).toBe("Digits, exactly 9 · mod11_weights_2_7");
    expect(ruleSummary({ kind: "digits_between", min: 5, max: 9 }, "")).toBe(
      "Digits, 5 to 9"
    );
    expect(ruleSummary({ kind: "custom", expression: "^A$" }, "")).toBe("^A$");
    expect(ruleSummary({ kind: "none" }, "ident_check.luhn")).toBe("luhn");
  });
});
