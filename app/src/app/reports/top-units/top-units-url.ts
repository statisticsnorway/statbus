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

/**
 * The Top Units page's state as its address holds it (owner 2026-11-28 16:38): the units of one
 * type, narrowed by a subset of Search's filters, graphed by one statistical variable. Every
 * filter uses Search's own parameter name and value form, so the same address fragment means the
 * same units on both pages and "Statistical Units" hands them over unchanged.
 */
export interface TopUnitsState {
  unitType: UnitType;
  /** The statistical variable graphed; null until the page knows the installation's variables. */
  variable: string | null;
  order: TopOrder;
  regionPath: string | null;
  activityPath: string | null;
  sectorPath: string | null;
  legalFormCodes: string[];
  statusCodes: string[];
  countryIds: string[];
}

export const VARIABLE = "variable";
export const ORDER = "order";

const UNIT_TYPES: readonly UnitType[] = ["enterprise", "legal_unit", "establishment", "power_group"];
const list = (value: string | null) => (value ?? "").split(",").filter((v) => v !== "");

export function readTopUnitsUrl(params: URLSearchParams): TopUnitsState {
  const unitType = params.get(UNIT_TYPE);
  return {
    unitType: UNIT_TYPES.includes(unitType as UnitType) ? (unitType as UnitType) : "enterprise",
    variable: params.get(VARIABLE) || null,
    order: params.get(ORDER) === "asc" ? "asc" : "desc",
    regionPath: params.get(REGION) || null,
    activityPath: params.get(ACTIVITY_CATEGORY_PATH) || null,
    sectorPath: params.get(SECTOR) || null,
    legalFormCodes: list(params.get(LEGAL_FORM)),
    statusCodes: list(params.get(STATUS)),
    countryIds: list(params.get(PHYSICAL_COUNTRY)).filter((id) => /^[0-9]+$/.test(id)),
  };
}

/** The filters as Search writes them, without the page's own variable and order. */
function filterParams(state: Omit<TopUnitsState, "variable" | "order">): URLSearchParams {
  const params = new URLSearchParams();
  params.set(UNIT_TYPE, state.unitType);
  if (state.regionPath) params.set(REGION, state.regionPath);
  if (state.activityPath) params.set(ACTIVITY_CATEGORY_PATH, state.activityPath);
  if (state.sectorPath) params.set(SECTOR, state.sectorPath);
  if (state.legalFormCodes.length) params.set(LEGAL_FORM, state.legalFormCodes.join(","));
  if (state.statusCodes.length) params.set(STATUS, state.statusCodes.join(","));
  if (state.countryIds.length) params.set(PHYSICAL_COUNTRY, state.countryIds.join(","));
  return params;
}

export function topUnitsUrl(state: TopUnitsState): string {
  const params = filterParams(state);
  if (state.variable) params.set(VARIABLE, state.variable);
  if (state.order !== "desc") params.set(ORDER, state.order);
  return `/reports/top-units?${params}`;
}

/** The same units in Search's list, in the order the page draws them. */
export function topUnitsSearchHref(state: TopUnitsState): string {
  const params = filterParams(state);
  if (state.variable) params.set("order", state.order === "desc" ? `${state.variable}.desc.nullslast` : `${state.variable}.asc`);
  return `/search?${params}`;
}

/**
 * The state after picking an option in a filter. A tree filter (region, activity, sector) holds
 * one path, and picking it again lifts it; a list filter (legal form, status, country) holds
 * several values, and picking one toggles it. As in Search.
 */
export function pickFilter(state: TopUnitsState, key: TreeKey | ListKey, value: string | null): TopUnitsState {
  if (key === "regionPath" || key === "activityPath" || key === "sectorPath") {
    return { ...state, [key]: value === state[key] ? null : value };
  }
  if (value === null) return state;
  const values = state[key];
  return { ...state, [key]: values.includes(value) ? values.filter((v) => v !== value) : [...values, value] };
}
export type TreeKey = "regionPath" | "activityPath" | "sectorPath";
export type ListKey = "legalFormCodes" | "statusCodes" | "countryIds";

/** The Top Units page for a Drilldown selection: its unit type, region, activity and variable. */
export function topUnitsHref({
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
  return topUnitsUrl({
    unitType,
    variable,
    order: "desc",
    regionPath,
    activityPath,
    sectorPath: null,
    legalFormCodes: [],
    statusCodes: [],
    countryIds: [],
  });
}

/**
 * The PostgREST filters for the units: each of Search's filters in the form Search sends it
 * (url-search-params.ts), so both pages select the same units.
 */
export function topUnitsRestFilters(state: TopUnitsState): [string, string][] {
  const filters: [string, string][] = [["unit_type", `eq.${state.unitType}`]];
  if (state.regionPath) filters.push(["physical_region_path", `cd.${state.regionPath}`]);
  if (state.activityPath) filters.push(["primary_activity_category_path", `cd.${state.activityPath}`]);
  if (state.sectorPath) filters.push(["sector_path", `cd.${state.sectorPath}`]);
  if (state.legalFormCodes.length) filters.push(["legal_form_code", `in.(${state.legalFormCodes.join(",")})`]);
  if (state.statusCodes.length) filters.push(["status_code", `in.(${state.statusCodes.join(",")})`]);
  if (state.countryIds.length) filters.push(["physical_country_id", `in.(${state.countryIds.join(",")})`]);
  return filters;
}
