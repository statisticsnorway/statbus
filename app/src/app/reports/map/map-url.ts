import {
  ACTIVITY_CATEGORY_PATH,
  LEGAL_FORM,
  PHYSICAL_COUNTRY,
  REGION,
  SECTOR,
  STATUS,
  UNIT_TYPE,
} from "@/app/search/filters/url-search-params";

/** Largest first ("desc") or smallest first ("asc") by the variable. */
export type TopOrder = "desc" | "asc";

/** How the page shows the units under its filters: their regions on a map, or the top units. */
export type MapView = "map" | "top";

/**
 * Reports → Map's state as its address holds it (owner 2026-11-28 21:07): the units of one type,
 * narrowed by filters, shown by one statistical variable as regions on a map or as the top units.
 * It is specialised: only what draws well, a filter of each kind, where Search shows everything.
 * Every filter uses Search's own parameter name and value form, so the same address fragment means
 * the same units on both pages and other pages can link here with filters set.
 */
export interface MapState {
  unitType: UnitType;
  view: MapView;
  /** The statistical variable shown; "count" for the number of units, null until known. */
  variable: string | null;
  /** The measures shown beside the variable as columns of the map's table, in the order checked. */
  shown: string[];
  order: TopOrder;
  regionPath: string | null;
  activityPath: string | null;
  sectorPath: string | null;
  /** One of each: the regions' figures come from statistical_unit_facet_drilldown, which takes one. */
  legalFormCode: string | null;
  statusCode: string | null;
  countryId: string | null;
}

export const VIEW = "view";
export const VARIABLE = "variable";
export const SHOWN = "shown";
export const ORDER = "order";
export const MAP_PATH = "/reports/map";
/** Top Units' own address (c71es0, owner 2026-11-29 19:20): its own entry in the Reports menu. */
export const TOP_UNITS_PATH = "/reports/top-units";

const UNIT_TYPES: readonly UnitType[] = ["enterprise", "legal_unit", "establishment", "power_group"];
/** Search's list filters hold several values; this page takes the first. */
const first = (value: string | null) => (value ?? "").split(",").find((v) => v !== "") ?? null;

/**
 * The view's address: each view is its own page (/reports/map, /reports/top-units), so the Reports
 * menu can name both. An old ?view=top on /reports/map still reads as Top Units.
 */
export function readMapUrl(params: URLSearchParams, pathname: string = MAP_PATH): MapState {
  const unitType = params.get(UNIT_TYPE);
  const country = first(params.get(PHYSICAL_COUNTRY));
  return {
    unitType: UNIT_TYPES.includes(unitType as UnitType) ? (unitType as UnitType) : "enterprise",
    view: pathname === TOP_UNITS_PATH || params.get(VIEW) === "top" ? "top" : "map",
    variable: params.get(VARIABLE) || null,
    shown: (params.get(SHOWN) ?? "").split(",").filter((k) => k !== ""),
    order: params.get(ORDER) === "asc" ? "asc" : "desc",
    regionPath: params.get(REGION) || null,
    activityPath: params.get(ACTIVITY_CATEGORY_PATH) || null,
    sectorPath: params.get(SECTOR) || null,
    legalFormCode: first(params.get(LEGAL_FORM)),
    statusCode: first(params.get(STATUS)),
    countryId: country && /^[0-9]+$/.test(country) ? country : null,
  };
}

/** The filters as Search writes them. */
function filterParams(state: MapState): URLSearchParams {
  const params = new URLSearchParams();
  params.set(UNIT_TYPE, state.unitType);
  if (state.regionPath) params.set(REGION, state.regionPath);
  if (state.activityPath) params.set(ACTIVITY_CATEGORY_PATH, state.activityPath);
  if (state.sectorPath) params.set(SECTOR, state.sectorPath);
  if (state.legalFormCode) params.set(LEGAL_FORM, state.legalFormCode);
  if (state.statusCode) params.set(STATUS, state.statusCode);
  if (state.countryId) params.set(PHYSICAL_COUNTRY, state.countryId);
  return params;
}

export function mapUrl(state: MapState): string {
  const params = filterParams(state);
  if (state.variable) params.set(VARIABLE, state.variable);
  if (state.shown.length > 0) params.set(SHOWN, state.shown.join(","));
  if (state.order !== "desc") params.set(ORDER, state.order);
  return `${state.view === "top" ? TOP_UNITS_PATH : MAP_PATH}?${params}`;
}

/** The same units in Search's list, in the order the page draws the top units. */
export function mapSearchHref(state: MapState): string {
  const params = filterParams(state);
  if (state.variable && state.variable !== "count") {
    params.set("order", state.order === "desc" ? `${state.variable}.desc.nullslast` : `${state.variable}.asc`);
  }
  return `/search?${params}`;
}

export type FilterKey = "regionPath" | "activityPath" | "sectorPath" | "legalFormCode" | "statusCode" | "countryId";

/** The state after picking an option in a filter: it is set, or lifted when picked again. */
export function pickFilter(state: MapState, key: FilterKey, value: string | null): MapState {
  return { ...state, [key]: value === state[key] ? null : value };
}

/** Reports → Map for a selection elsewhere (the Drilldown): unit type, region, activity, variable. */
export function mapHref({
  unitType,
  regionPath,
  activityPath,
  variable,
}: {
  unitType: UnitType;
  regionPath: string | null;
  activityPath: string | null;
  variable: string | null;
}): string {
  return mapUrl({
    unitType,
    view: "map",
    variable,
    shown: [],
    order: "desc",
    regionPath,
    activityPath,
    sectorPath: null,
    legalFormCode: null,
    statusCode: null,
    countryId: null,
  });
}

/**
 * The arguments for statistical_unit_facet_drilldown: the regions' figures under every filter but
 * the region's own level, computed for the region branch only (4mbvvw). The legal form and
 * status are passed by id, so their codes are looked up.
 */
export function regionFacetParams(
  state: MapState,
  validOn: string,
  ids: { legalFormId: number | null; statusId: number | null }
): URLSearchParams {
  const params = new URLSearchParams({ unit_type: state.unitType, valid_on: validOn, facets: "{region}" });
  if (state.regionPath) params.set("region_path", state.regionPath);
  if (state.activityPath) params.set("activity_category_path", state.activityPath);
  if (state.sectorPath) params.set("sector_path", state.sectorPath);
  if (ids.legalFormId != null) params.set("legal_form_id", String(ids.legalFormId));
  if (ids.statusId != null) params.set("status_id", String(ids.statusId));
  if (state.countryId) params.set("country_id", state.countryId);
  return params;
}
