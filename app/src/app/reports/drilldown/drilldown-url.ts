import { filtersOf, readReportsFilters, reportsFilterParams, type ReportsFilters } from "@/app/reports/reports-filters";

/**
 * The Drilldown's state as its address holds it, so Back and Forward step through the drill and
 * a link opens the same view (owner 2026-11-28 16:55): the Insight reports' shared filters
 * (ReportsFilters, c71es0), of which the region and activity are the two panels' drill, and what
 * the bars measure.
 */
export interface DrilldownUrlState extends ReportsFilters {
  /** What the bars measure: "count", the number of units, or a variable code. */
  measure: string;
}

export const MEASURE = "measure";
export const DRILLDOWN_PATH = "/reports/drilldown";

/** The state an address describes; what it leaves out takes the Drilldown's defaults. */
export function readDrilldownUrl(params: URLSearchParams): DrilldownUrlState {
  return { ...readReportsFilters(params), measure: params.get(MEASURE) || "count" };
}

/**
 * The address of a state, the filters as every Insight view writes them and the measure when it
 * is not the number of units, in a fixed order so the same state always has the same address.
 */
export function drilldownUrl(pathname: string, state: DrilldownUrlState): string {
  const params = reportsFilterParams(state);
  if (state.measure !== "count") params.set(MEASURE, state.measure);
  return `${pathname}?${params}`;
}

/**
 * The Drilldown for the same units another view shows (the view toggle, c71es0): its filters, and
 * the variable it shows as what the bars measure.
 */
export function drilldownViewHref(filters: ReportsFilters, variable: string | null): string {
  return drilldownUrl(DRILLDOWN_PATH, { ...filtersOf(filters), measure: variable ?? "count" });
}
