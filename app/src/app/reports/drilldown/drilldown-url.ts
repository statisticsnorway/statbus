import { ACTIVITY_CATEGORY_PATH, REGION, UNIT_TYPE } from "@/app/search/filters/url-search-params";

/**
 * The Drilldown's state as its address holds it, so Back and Forward step through the drill and
 * a link opens the same view (owner 2026-11-28 16:55). The region and activity use Search's own
 * parameter names, so the same words mean the same choice on both pages.
 */
export interface DrilldownUrlState {
  unitType: UnitType;
  regionPath: string | null;
  activityPath: string | null;
  /** What the bars measure: "count", the number of units, or a variable code. */
  measure: string;
}

export const MEASURE = "measure";

const UNIT_TYPES: readonly UnitType[] = ["enterprise", "legal_unit", "establishment", "power_group"];

/** The state an address describes; what it leaves out takes the Drilldown's defaults. */
export function readDrilldownUrl(params: URLSearchParams): DrilldownUrlState {
  const unitType = params.get(UNIT_TYPE);
  return {
    unitType: UNIT_TYPES.includes(unitType as UnitType) ? (unitType as UnitType) : "enterprise",
    regionPath: params.get(REGION) || null,
    activityPath: params.get(ACTIVITY_CATEGORY_PATH) || null,
    measure: params.get(MEASURE) || "count",
  };
}

/**
 * The address of a state, with only what differs from the defaults, in a fixed order so the same
 * state always has the same address.
 */
export function drilldownUrl(pathname: string, state: DrilldownUrlState): string {
  const params = new URLSearchParams();
  if (state.unitType !== "enterprise") params.set(UNIT_TYPE, state.unitType);
  if (state.regionPath) params.set(REGION, state.regionPath);
  if (state.activityPath) params.set(ACTIVITY_CATEGORY_PATH, state.activityPath);
  if (state.measure !== "count") params.set(MEASURE, state.measure);
  const query = params.toString();
  return query ? `${pathname}?${query}` : pathname;
}
