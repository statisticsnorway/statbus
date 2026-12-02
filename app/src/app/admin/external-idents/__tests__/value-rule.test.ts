import {
  explainExpression,
  expressionFromRuleForm,
  ruleFormFromExpression,
} from "../value-rule";

describe("value rule forms", () => {
  it("writes and recognises digits exactly N", () => {
    expect(expressionFromRuleForm({ kind: "digits_exactly", length: 9 })).toBe(
      "^[0-9]{9}$"
    );
    expect(ruleFormFromExpression("^[0-9]{9}$")).toEqual({
      kind: "digits_exactly",
      length: 9,
    });
  });

  it("writes and recognises digits N to M", () => {
    expect(
      expressionFromRuleForm({ kind: "digits_between", min: 5, max: 9 })
    ).toBe("^[0-9]{5,9}$");
    expect(ruleFormFromExpression("^[0-9]{5,9}$")).toEqual({
      kind: "digits_between",
      min: 5,
      max: 9,
    });
  });

  it("keeps any other expression as written", () => {
    expect(ruleFormFromExpression("^[A-Z]{2}[0-9]{6}$")).toEqual({
      kind: "custom",
      expression: "^[A-Z]{2}[0-9]{6}$",
    });
    expect(ruleFormFromExpression("^\\d{9}$")).toEqual({
      kind: "custom",
      expression: "^\\d{9}$",
    });
    expect(ruleFormFromExpression(null)).toEqual({ kind: "none" });
  });
});

describe("explaining an expression", () => {
  it("explains each part in plain English", () => {
    expect(explainExpression("^[A-Z]{2}[0-9]{6}$")).toEqual({
      explained: true,
      lines: [
        "start of the value",
        "one of A-Z, exactly 2 times",
        "one of 0-9, exactly 6 times",
        "end of the value",
      ],
    });
    expect(explainExpression("^(NO)?[0-9]{9,}$")).toEqual({
      explained: true,
      lines: [
        "start of the value",
        '(the text "NO"), optional',
        "one of 0-9, at least 9 times",
        "end of the value",
      ],
    });
  });

  it("says it cannot explain a PostgreSQL-only construct", () => {
    expect(explainExpression("^[[:digit:]]{9}$").explained).toBe(false);
    expect(explainExpression("^\\m[0-9]+\\M$").explained).toBe(false);
    expect(explainExpression("(?x) [0-9]+").explained).toBe(false);
  });
});
