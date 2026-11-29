import {
  ACTIVITY_CATEGORY_PATH,
  LEGAL_FORM,
  PHYSICAL_COUNTRY,
  REGION,
  SECTOR,
  STATUS,
  UNIT_TYPE,
} from "@/app/search/filters/url-search-params";

/**
 * The units the Insight reports look at (c71es0, owner 2026-11-29 19:59, 20:02): one type, narrowed
 * by one value of each filter. Drilldown, Map and Top Units are three views of the same units, so
 * they read and write this one set in the address, in Search's own parameter names and value forms:
 * the same address fragment means the same units on every view and in Search, and the view toggle
 * carries it unchanged. One value per filter, because statistical_unit_facet_drilldown, which gives
 * the Drilldown's and the Map's figures, takes one; Search remains the place for several.
 */
export interface ReportsFilters {
  unitType: UnitType;
  regionPath: string | null;
  activityPath: string | null;
  sectorPath: string | null;
  legalFormCode: string | null;
  statusCode: string | null;
  countryId: string | null;
}

/** A filter that narrows the units, as against the unit type, which says which units they are. */
export type FilterKey =
  | "regionPath"
  | "activityPath"
  | "sectorPath"
  | "legalFormCode"
  | "statusCode"
  | "countryId";

export const FILTER_KEYS: readonly FilterKey[] = [
  "regionPath",
  "activityPath",
  "sectorPath",
  "legalFormCode",
  "statusCode",
  "countryId",
];

/** No filter: every unit of the type. */
export const NO_FILTERS: Record<FilterKey, null> = {
  regionPath: null,
  activityPath: null,
  sectorPath: null,
  legalFormCode: null,
  statusCode: null,
  countryId: null,
};

const UNIT_TYPES: readonly UnitType[] = [
  "enterprise",
  "legal_unit",
  "establishment",
  "power_group",
];
/** Search's list filters hold several values; the reports take the first. */
const first = (value: string | null) =>
  (value ?? "").split(",").find((v) => v !== "") ?? null;

/** The units an address names; what it leaves out is every unit, of enterprises. */
export function readReportsFilters(params: URLSearchParams): ReportsFilters {
  const unitType = params.get(UNIT_TYPE);
  const country = first(params.get(PHYSICAL_COUNTRY));
  return {
    unitType: UNIT_TYPES.includes(unitType as UnitType)
      ? (unitType as UnitType)
      : "enterprise",
    regionPath: params.get(REGION) || null,
    activityPath: params.get(ACTIVITY_CATEGORY_PATH) || null,
    sectorPath: params.get(SECTOR) || null,
    legalFormCode: first(params.get(LEGAL_FORM)),
    statusCode: first(params.get(STATUS)),
    countryId: country && /^[0-9]+$/.test(country) ? country : null,
  };
}

/** The filters as Search writes them, in a fixed order, so the same units have the same address. */
export function reportsFilterParams(filters: ReportsFilters): URLSearchParams {
  const params = new URLSearchParams();
  params.set(UNIT_TYPE, filters.unitType);
  if (filters.regionPath) params.set(REGION, filters.regionPath);
  if (filters.activityPath)
    params.set(ACTIVITY_CATEGORY_PATH, filters.activityPath);
  if (filters.sectorPath) params.set(SECTOR, filters.sectorPath);
  if (filters.legalFormCode) params.set(LEGAL_FORM, filters.legalFormCode);
  if (filters.statusCode) params.set(STATUS, filters.statusCode);
  if (filters.countryId) params.set(PHYSICAL_COUNTRY, filters.countryId);
  return params;
}

/** Only the filters of a larger state (a view's), so a view's own choices do not travel as filters. */
export function filtersOf(state: ReportsFilters): ReportsFilters {
  const {
    unitType,
    regionPath,
    activityPath,
    sectorPath,
    legalFormCode,
    statusCode,
    countryId,
  } = state;
  return {
    unitType,
    regionPath,
    activityPath,
    sectorPath,
    legalFormCode,
    statusCode,
    countryId,
  };
}

/** The state after picking an option in a filter: it is set, or lifted when picked again. */
export function pickFilter<S extends ReportsFilters>(
  state: S,
  key: FilterKey,
  value: string | null
): S {
  return { ...state, [key]: value === state[key] ? null : value };
}

/** The same units in Search's list, in Search's order when one is given ("employees.desc.nullslast"). */
export function reportsSearchHref(
  filters: ReportsFilters,
  order?: string | null
): string {
  const params = reportsFilterParams(filters);
  if (order) params.set("order", order);
  return `/search?${params}`;
}

/** The legal form and status as statistical_unit_facet_drilldown takes them: by id. */
export interface FilterIds {
  legalFormId: number | null;
  statusId: number | null;
}

/**
 * The arguments for statistical_unit_facet_drilldown under every filter: the one canonical sum the
 * Drilldown's bars and the Map's circles are drawn from. `facets` names the branches computed
 * (4mbvvw): the Map draws regions only, the Drilldown regions and activities.
 */
export function facetFilterParams(
  filters: ReportsFilters,
  validOn: string,
  ids: FilterIds,
  facets: string
): URLSearchParams {
  const params = new URLSearchParams({
    unit_type: filters.unitType,
    valid_on: validOn,
    facets,
  });
  if (filters.regionPath) params.set("region_path", filters.regionPath);
  if (filters.activityPath)
    params.set("activity_category_path", filters.activityPath);
  if (filters.sectorPath) params.set("sector_path", filters.sectorPath);
  if (ids.legalFormId != null)
    params.set("legal_form_id", String(ids.legalFormId));
  if (ids.statusId != null) params.set("status_id", String(ids.statusId));
  if (filters.countryId) params.set("country_id", filters.countryId);
  return params;
}

/**
 * The ids of the legal form and status codes, or null while a code set is not yet known (the
 * lookups are still read): a request without them would be for more units than the filters say.
 */
export function filterIds(
  filters: ReportsFilters,
  lookups: {
    allLegalForms: { code: string | null; id: number | null }[];
    allStatuses: { code: string; id: number }[];
  }
): FilterIds | null {
  const legalFormId = filters.legalFormCode
    ? (lookups.allLegalForms.find((l) => l.code === filters.legalFormCode)
        ?.id ?? null)
    : null;
  const statusId = filters.statusCode
    ? (lookups.allStatuses.find((s) => s.code === filters.statusCode)?.id ??
      null)
    : null;
  if (
    (filters.legalFormCode && legalFormId == null) ||
    (filters.statusCode && statusId == null)
  )
    return null;
  return { legalFormId, statusId };
}

/** The Insight views of the same units, in the view toggle's order. */
export type ReportsView = "drilldown" | "map" | "top";
