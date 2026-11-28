import { ACTIVITY_CATEGORY_PATH, REGION, UNIT_TYPE } from "@/app/search/filters/url-search-params";

/** How the region panel draws its regions: as bars, or as circles on a map beside their table. */
export type RegionView = "bars" | "map";

/**
 * The Drilldown's state as its address holds it, so Back and Forward step through the drill and
 * a link opens the same view (owner 2026-11-28 16:55). The region and activity use Search's own
 * parameter names, so the same words mean the same choice on both pages.
 */
export interface DrilldownUrlState {
  unitType: UnitType;
  regionPath: string | null;
  activityPath: string | null;
  view: RegionView;
  /** The primary measure: "count" or a variable code. */
  measure: string;
  /** The measures shown, the primary among them, in the order they were added. */
  shown: string[];
}

export const VIEW = "view";
export const MEASURE = "measure";
export const SHOWN = "shown";

const UNIT_TYPES: readonly UnitType[] = ["enterprise", "legal_unit", "establishment", "power_group"];

/** The state an address describes; what it leaves out takes the Drilldown's defaults. */
export function readDrilldownUrl(params: URLSearchParams): DrilldownUrlState {
  const unitType = params.get(UNIT_TYPE);
  const measure = params.get(MEASURE) || "count";
  const shown = (params.get(SHOWN) ?? "").split(",").filter((k) => k !== "");
  return {
    unitType: UNIT_TYPES.includes(unitType as UnitType) ? (unitType as UnitType) : "enterprise",
    regionPath: params.get(REGION) || null,
    activityPath: params.get(ACTIVITY_CATEGORY_PATH) || null,
    view: params.get(VIEW) === "map" ? "map" : "bars",
    measure,
    shown: shown.includes(measure) ? shown : [measure, ...shown],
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
  if (state.view !== "bars") params.set(VIEW, state.view);
  if (state.measure !== "count") params.set(MEASURE, state.measure);
  const others = state.shown.filter((k) => k !== state.measure);
  if (others.length > 0) params.set(SHOWN, [state.measure, ...others].join(","));
  const query = params.toString();
  return query ? `${pathname}?${query}` : pathname;
}
