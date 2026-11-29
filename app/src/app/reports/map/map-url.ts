import {
  facetFilterParams,
  filtersOf,
  readReportsFilters,
  reportsFilterParams,
  reportsSearchHref,
  type FilterIds,
  type ReportsFilters,
} from "@/app/reports/reports-filters";

/** Largest first ("desc") or smallest first ("asc") by the variable. */
export type TopOrder = "desc" | "asc";

/** How the page shows the units under its filters: their regions on a map, or the top units. */
export type MapView = "map" | "top";

/**
 * Reports → Map's state as its address holds it (owner 2026-11-28 21:07): the units under the
 * Insight reports' shared filters (ReportsFilters, c71es0), shown by one statistical variable as
 * regions on a map or as the top units. It is specialised: only what draws well, a filter of each
 * kind, where Search shows everything.
 */
export interface MapState extends ReportsFilters {
  view: MapView;
  /** The statistical variable shown; "count" for the number of units, null until known. */
  variable: string | null;
  /** The measures shown beside the variable as columns of the map's table, in the order checked. */
  shown: string[];
  order: TopOrder;
}

export const VIEW = "view";
export const VARIABLE = "variable";
export const SHOWN = "shown";
export const ORDER = "order";
export const MAP_PATH = "/reports/map";
/** Top Units' own address (c71es0, owner 2026-11-29 19:20): its own entry in the Reports menu. */
export const TOP_UNITS_PATH = "/reports/top-units";

/**
 * The view's address: each view is its own page (/reports/map, /reports/top-units), so the Reports
 * menu can name both. An old ?view=top on /reports/map still reads as Top Units.
 */
export function readMapUrl(params: URLSearchParams, pathname: string = MAP_PATH): MapState {
  return {
    ...readReportsFilters(params),
    view: pathname === TOP_UNITS_PATH || params.get(VIEW) === "top" ? "top" : "map",
    variable: params.get(VARIABLE) || null,
    shown: (params.get(SHOWN) ?? "").split(",").filter((k) => k !== ""),
    order: params.get(ORDER) === "asc" ? "asc" : "desc",
  };
}

export function mapUrl(state: MapState): string {
  const params = reportsFilterParams(state);
  if (state.variable) params.set(VARIABLE, state.variable);
  if (state.shown.length > 0) params.set(SHOWN, state.shown.join(","));
  if (state.order !== "desc") params.set(ORDER, state.order);
  return `${state.view === "top" ? TOP_UNITS_PATH : MAP_PATH}?${params}`;
}

/** The same units in Search's list, in the order the page draws the top units. */
export function mapSearchHref(state: MapState): string {
  const order =
    state.variable && state.variable !== "count"
      ? state.order === "desc"
        ? `${state.variable}.desc.nullslast`
        : `${state.variable}.asc`
      : null;
  return reportsSearchHref(filtersOf(state), order);
}

/** The Map's and Top Units' own choices beyond the filters and the variable. */
export type MapExtras = Pick<MapState, "shown" | "order">;

/**
 * The Map or Top Units for the same units another view shows (the view toggle, c71es0): its
 * filters, and the variable it measured by, so the Map draws what the Drilldown's bars showed.
 * Between Map and Top Units the columns shown and the order go along too.
 */
export function mapViewHref(
  view: MapView,
  filters: ReportsFilters,
  variable: string | null,
  keep: MapExtras = { shown: [], order: "desc" }
): string {
  return mapUrl({ ...filtersOf(filters), view, variable, shown: keep.shown, order: keep.order });
}

/**
 * The arguments for statistical_unit_facet_drilldown: the regions' figures under every filter but
 * the region's own level, computed for the region branch only (4mbvvw).
 */
export function regionFacetParams(state: MapState, validOn: string, ids: FilterIds): URLSearchParams {
  return facetFilterParams(state, validOn, ids, "{region}");
}
