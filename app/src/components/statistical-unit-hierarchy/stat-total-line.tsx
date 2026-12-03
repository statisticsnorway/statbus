"use client";
import type { Tables } from "@/lib/database.types";
import { thousandSeparator } from "@/lib/number-utils";
import { legalUnitTotalFormula } from "./total-formula";
import { TotalLine } from "./total-line";

/**
 * Under a variable's own value on a unit's Statistical variables page (batabk, 3m95em): the unit's
 * total (Σ) from statistical_unit.stats_summary, written as the Links tree writes it. A legal unit's
 * line shows how its total was made from its own value and its establishments', "Σ 740 = 12 + 728"
 * or "Σ 26 = max(26, 26)" (legalUnitTotalFormula); an enterprise's total is the sum of its legal
 * units' and reads "Σ 740". Read-only.
 */
export function StatTotalLine({
  unitType,
  statDefinition,
  own,
  total,
  establishmentValues = [],
}: {
  readonly unitType: "legal_unit" | "enterprise";
  readonly statDefinition: Tables<"stat_definition_enabled">;
  readonly own?: number;
  readonly total: unknown;
  readonly establishmentValues?: readonly number[];
}) {
  if (typeof total !== "number") return null;
  const formula =
    unitType === "legal_unit" && typeof own === "number"
      ? legalUnitTotalFormula(own, total, establishmentValues)
      : undefined;
  return (
    <TotalLine
      sum={String(thousandSeparator(total))}
      formula={formula}
      unitType={unitType}
      variableName={statDefinition.name ?? statDefinition.code ?? ""}
      rule={statDefinition.lu_es_rollup}
    />
  );
}
