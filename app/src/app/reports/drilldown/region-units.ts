import { fetchWithAuthRefresh } from "@/context/RestClientStore";

/** One unit of a region, as the Drilldown lists its contributors at the lowest level. */
export interface RegionUnit {
  unit_type: UnitType;
  unit_id: number;
  name: string;
  stats_summary: Record<string, { sum?: number; count?: number } | string> | null;
}

/** Largest first ("desc") or smallest first ("asc") by the primary variable. */
export type UnitOrder = "desc" | "asc";

/**
 * The order the Drilldown's contributors are read in, in Search's own words, so the list here and
 * the Search list it links to agree. Units that do not report the variable come last either way.
 */
export function unitOrderParam(variable: string, order: UnitOrder): string {
  return order === "desc" ? `${variable}.desc.nullslast` : `${variable}.asc`;
}

/**
 * The first units of a region at a date, within the Drilldown's activity when one is chosen,
 * ordered by a variable: the units that make up the region's total.
 */
export async function readRegionUnits(
  unitType: UnitType,
  regionPath: string,
  activityPath: string | null,
  validOn: string,
  variable: string,
  order: UnitOrder
): Promise<RegionUnit[]> {
  const url =
    `/rest/statistical_unit?select=unit_type,unit_id,name,stats_summary` +
    `&unit_type=eq.${unitType}&physical_region_path=cd.${regionPath}` +
    (activityPath ? `&primary_activity_category_path=cd.${activityPath}` : "") +
    `&existence_from=lte.${validOn}&existence_until=gt.${validOn}` +
    `&order=stats_summary->${variable}->sum.${order}.nullslast,name.asc&limit=25`;
  const response = await fetchWithAuthRefresh(url, { headers: { Accept: "application/json" } });
  if (!response.ok) throw new Error(`${response.status} ${(await response.text()).slice(0, 300)}`);
  return (await response.json()) as RegionUnit[];
}
