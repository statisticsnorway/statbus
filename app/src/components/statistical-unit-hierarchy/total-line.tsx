"use client";
import type { Enums } from "@/lib/database.types";
import { TotalRuleInfo, type TotalUnitType } from "./total-rule-info";

/**
 * A unit's total (Σ) of one variable as the Links tree shows it (s465ff): "Σ 728", then
 * "= max(11, 11)" when a formula is given, then the ⓘ that explains the rule. The Links tree and a
 * unit's Statistical variables page (batabk) show the same line, so a total reads the same in both.
 */
export function TotalLine({
  sum,
  formula,
  unitType,
  variableName,
  rule,
}: {
  /** The total, already formatted for display. */
  readonly sum: string;
  readonly formula?: { readonly text: string; readonly rule: "sum" | "max" };
  /** Whose total it is; without it there is no ⓘ (an establishment has no total of its own). */
  readonly unitType?: TotalUnitType;
  readonly variableName: string;
  readonly rule?: Enums<"lu_es_rollup"> | null;
}) {
  return (
    <div
      className="inline-flex items-baseline gap-1 whitespace-nowrap"
      data-total-formula={formula?.text ?? ""}
    >
      {/* Greek capital sigma (U+03A3), a letter on the text's baseline; the n-ary summation sign
          U+2211 is a large operator that sits below the line beside the number. */}
      <span className="text-sm font-semibold">&#931;</span>
      <span className="text-sm font-semibold">{sum}</span>
      {formula && (
        <span className="text-xs text-gray-500">= {formula.text}</span>
      )}
      {unitType && (
        <TotalRuleInfo
          unitType={unitType}
          variableName={variableName}
          rule={formula?.rule ?? rule ?? null}
        />
      )}
    </div>
  );
}
