import { fetchWithAuthRefresh } from "@/context/RestClientStore";
import type { TopOrder } from "./top-units-url";

/** One unit, as Top Units draws it. */
export interface TopUnit {
  unit_type: UnitType;
  unit_id: number;
  name: string;
  stats_summary: Record<string, { sum?: number; count?: number } | string> | null;
}

/** How many units Top Units draws: enough to see who carries a total, few enough to read. */
export const TOP_UNITS = 15;

/**
 * The first units at a date that pass the filters, ordered by a variable. Only units that report
 * the variable are drawn, largest or smallest first: a unit without it is not part of its total,
 * and drawn as a bar of 0 it would read as one. The order is the one
 * admin.generate_statistical_unit_jsonb_indices builds an index for
 * (su_ss_<code>_sum_desc_idx and _asc_idx: the jsonb sum, then unit_type, unit_id), the same as
 * Search's, so the units come from the index in milliseconds even for the whole country.
 */
export async function readTopUnits(
  filters: readonly [string, string][],
  validOn: string,
  variable: string,
  order: TopOrder
): Promise<TopUnit[]> {
  const params = new URLSearchParams({ select: "unit_type,unit_id,name,stats_summary" });
  for (const [name, value] of filters) params.append(name, value);
  params.append(`stats_summary->${variable}->sum`, "not.is.null");
  params.append("existence_from", `lte.${validOn}`);
  params.append("existence_until", `gt.${validOn}`);
  params.append(
    "order",
    `stats_summary->${variable}->sum.${order === "desc" ? "desc.nullslast" : "asc"},unit_type.asc,unit_id.asc`
  );
  params.append("limit", String(TOP_UNITS));
  const response = await fetchWithAuthRefresh(`/rest/statistical_unit?${params}`, {
    headers: { Accept: "application/json" },
  });
  if (!response.ok) throw new Error(`${response.status} ${(await response.text()).slice(0, 300)}`);
  return (await response.json()) as TopUnit[];
}
