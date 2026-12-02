"use client";
import type { Tables } from "@/lib/database.types";
import { thousandSeparator } from "@/lib/number-utils";
import { legalUnitTotalFormula } from "./total-formula";
import { TotalLine } from "./total-line";

/**
 * Under a variable's own value on a unit's Statistical variables page (batabk): the unit's total (Σ)
 * from statistical_unit.stats_summary, as the Links tree writes it. A legal unit's line adds
 * "= max(own, establishments)" only when its variable's max rule decided the total, so a summed
 * total reads "Σ 728"; an enterprise's total is the sum of its legal units'. Read-only.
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
      formula={formula?.rule === "max" ? formula : undefined}
      unitType={unitType}
      variableName={statDefinition.name ?? statDefinition.code ?? ""}
      rule={statDefinition.lu_es_rollup}
    />
  );
}
