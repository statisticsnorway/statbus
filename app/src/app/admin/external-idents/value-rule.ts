import { parse } from "regexp-tree";
import type { AstNode, Char, ClassRange, Quantifier } from "regexp-tree/ast";

/**
 * The simple forms the admin page writes into external_ident_type.value_expression and
 * recognises again. Any other expression is a custom expression, shown as written.
 * Whether a value passes is decided by the database (public.external_ident_value_error),
 * never here: PostgreSQL's regular expressions differ from JavaScript's.
 */
export type ValueRuleForm =
  | { kind: "none" }
  | { kind: "digits_exactly"; length: number }
  | { kind: "digits_between"; min: number; max: number }
  | { kind: "custom"; expression: string };

const DIGITS_EXACTLY = /^\^\[0-9\]\{(\d+)\}\$$/;
const DIGITS_BETWEEN = /^\^\[0-9\]\{(\d+),(\d+)\}\$$/;

export function ruleFormFromExpression(
  expression: string | null | undefined
): ValueRuleForm {
  if (!expression) return { kind: "none" };
  const exactly = DIGITS_EXACTLY.exec(expression);
  if (exactly) return { kind: "digits_exactly", length: Number(exactly[1]) };
  const between = DIGITS_BETWEEN.exec(expression);
  if (between) {
    return {
      kind: "digits_between",
      min: Number(between[1]),
      max: Number(between[2]),
    };
  }
  return { kind: "custom", expression };
}

export function expressionFromRuleForm(form: ValueRuleForm): string {
  switch (form.kind) {
    case "none":
      return "";
    case "digits_exactly":
      return `^[0-9]{${form.length}}$`;
    case "digits_between":
      return `^[0-9]{${form.min},${form.max}}$`;
    case "custom":
      return form.expression;
  }
}

/**
 * The message the database gives when rule_message is empty (admin.external_ident_rule_sql):
 * short, naming the type; the expression is in the explanation behind the (i).
 */
export function generatedRuleMessage(typeName: string): string {
  return `Not a valid ${typeName}`;
}

/**
 * The expression explained in plain English, one line per part, using regexp-tree's parser.
 * regexp-tree reads JavaScript syntax; a PostgreSQL-only construct it cannot read gives
 * `explained: false`, and the page shows the expression as written.
 */
export type RuleExplanation =
  | { explained: true; lines: string[] }
  | { explained: false; reason: string };

/**
 * PostgreSQL constructs JavaScript reads differently or not at all: bracket classes such as
 * [[:digit:]], the word and string escapes \m \M \y \Y \A \Z, embedded options (?x) and the
 * *** director. regexp-tree would parse some of them as something else, so they are not explained.
 */
const POSTGRESQL_ONLY = /\[\[[:.=]|\\[mMyYAZ]|\(\?[a-z]+\)|^\*\*\*/;

export function explainExpression(expression: string): RuleExplanation {
  const postgresqlOnly = POSTGRESQL_ONLY.exec(expression);
  if (postgresqlOnly) {
    return {
      explained: false,
      reason: `PostgreSQL-only construct ${postgresqlOnly[0]}`,
    };
  }
  try {
    const ast = parse(`/${expression.replace(/\//g, "\\/")}/`);
    return { explained: true, lines: describeSequence(ast.body) };
  } catch (error) {
    return {
      explained: false,
      reason: error instanceof Error ? error.message : String(error),
    };
  }
}

function describeSequence(node: AstNode | null): string[] {
  if (!node) return ["nothing"];
  if (node.type === "Alternative") {
    return mergeLiterals(node.expressions).map(describe);
  }
  return [describe(node)];
}

/** Consecutive plain characters read as one piece of text, e.g. "NO" rather than N, O. */
function mergeLiterals(nodes: AstNode[]): AstNode[] {
  const merged: AstNode[] = [];
  for (const node of nodes) {
    const previous = merged[merged.length - 1];
    if (
      node.type === "Char" &&
      node.kind === "simple" &&
      previous?.type === "Char" &&
      previous.kind === "simple"
    ) {
      merged[merged.length - 1] = {
        ...previous,
        value: previous.value + node.value,
      };
    } else {
      merged.push(node);
    }
  }
  return merged;
}

function describe(node: AstNode): string {
  switch (node.type) {
    case "Assertion":
      if (node.kind === "^") return "start of the value";
      if (node.kind === "$") return "end of the value";
      if (node.kind === "\\b" || node.kind === "\\B") return "a word boundary";
      if (node.kind !== "Lookahead" && node.kind !== "Lookbehind") {
        return "a part that cannot be explained";
      }
      return `${node.negative ? "not followed" : "followed"} by: ${describeSequence(node.assertion).join(", ")}`;
    case "Char":
      return describeChar(node);
    case "CharacterClass": {
      const members = node.expressions.map(describeClassMember).join(", ");
      return node.negative
        ? `any character except ${members}`
        : `one of ${members}`;
    }
    case "Repetition":
      return `${describe(node.expression)}, ${describeQuantifier(node.quantifier)}`;
    case "Group":
      return `(${describeSequence(node.expression).join(", then ")})`;
    case "Disjunction":
      return `either ${node.left ? describeSequence(node.left).join(", then ") : "nothing"} or ${node.right ? describeSequence(node.right).join(", then ") : "nothing"}`;
    case "Alternative":
      return describeSequence(node).join(", then ");
    case "Backreference":
      return `the same text as group ${node.reference}`;
    default:
      return "a part that cannot be explained";
  }
}

function describeChar(node: Char): string {
  if (node.kind === "meta") {
    const meta: Record<string, string> = {
      "\\d": "a digit",
      "\\D": "a non-digit",
      "\\w": "a letter, digit or underscore",
      "\\W": "a character other than a letter, digit or underscore",
      "\\s": "a space",
      "\\S": "a non-space character",
      ".": "any character",
    };
    return meta[node.value] ?? node.value;
  }
  return `the text "${node.value}"`;
}

function describeClassMember(member: Char | ClassRange): string {
  if (member.type === "ClassRange") {
    return `${member.from.value}-${member.to.value}`;
  }
  return member.kind === "meta" ? describeChar(member) : member.value;
}

function describeQuantifier(quantifier: Quantifier): string {
  switch (quantifier.kind) {
    case "?":
      return "optional";
    case "*":
      return "any number of times";
    case "+":
      return "one or more times";
    case "Range":
      if (quantifier.to === quantifier.from) {
        return `exactly ${quantifier.from} times`;
      }
      if (quantifier.to === undefined) {
        return `at least ${quantifier.from} times`;
      }
      return `${quantifier.from} to ${quantifier.to} times`;
  }
}

/** A check function's name without its schema: ident_check.luhn is shown as luhn. */
export function checkFunctionShortName(name: string): string {
  return name.slice(name.lastIndexOf(".") + 1);
}

/**
 * What uses a check function, read from the "Used by ..." sentence of its
 * COMMENT ON FUNCTION (public.ident_check_function.description), without the
 * parenthesised expression it is paired with: "Used by the Norwegian
 * organisation number (with ^[0-9]{9}$)." gives "Norwegian organisation number".
 * Null when the comment has no such sentence.
 */
export function checkFunctionUsedBy(
  description: string | null | undefined
): string | null {
  const match = /\bUsed by (?:the )?([^(.]+)/.exec(description ?? "");
  return match ? match[1].trim() : null;
}

/** The dropdown text of a check function: its name, and what uses it. */
export function checkFunctionOptionLabel(fn: {
  name: string;
  description: string | null;
}): string {
  const usedBy = checkFunctionUsedBy(fn.description);
  const name = checkFunctionShortName(fn.name);
  return usedBy ? `${name}: ${usedBy}` : name;
}

/** One line for a rule: its form and check function, e.g. "Digits, exactly 9 · mod11_weights_2_7". */
export function ruleSummary(
  form: ValueRuleForm,
  checkFunction: string
): string {
  const parts: string[] = [];
  switch (form.kind) {
    case "digits_exactly":
      parts.push(`Digits, exactly ${form.length}`);
      break;
    case "digits_between":
      parts.push(`Digits, ${form.min} to ${form.max}`);
      break;
    case "custom":
      if (form.expression !== "") parts.push(form.expression);
      break;
  }
  if (checkFunction !== "") parts.push(checkFunctionShortName(checkFunction));
  return parts.join(" · ");
}
