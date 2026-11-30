import { fetchWithAuthRefresh } from "@/context/RestClientStore";
import { searchFilterApiParams, searchOrderApiParam, type SearchPageData } from "@/atoms/search";
import { deriveStateFromUrl } from "@/app/search/derive-state-from-url";
import type { Tables } from "@/lib/database.types";
import { mapSearchHref, type MapState } from "./map-url";

/** One unit, as Top Units draws it. */
export interface TopUnit {
  unit_type: UnitType;
  unit_id: number;
  name: string;
  stats_summary: Record<string, { sum?: number; count?: number } | string> | null;
}

/** How many units Top Units draws: enough to see who carries a total, few enough to read. */
export const TOP_UNITS = 15;

/** The lookups Search translates its address with. */
export interface SearchLookups {
  externalIdentTypes: Tables<"external_ident_type_enabled">[];
  statDefinitions: Tables<"stat_definition_enabled">[];
  allDataSources: SearchPageData["allDataSources"];
}

/**
 * Top Units' request is the first page of the Search its "Statistical Units" button opens
 * (mapSearchHref), translated by Search's own code (deriveStateFromUrl, searchFilterApiParams,
 * searchOrderApiParam), so the bars are the first rows of that list. The page adds two things:
 * only units that report the variable, since a unit without it is not part of its total and drawn
 * as a bar of 0 it would read as one, and the number of bars. The order is the variable's sum,
 * then unit_type, unit_id, read from its index (admin.generate_statistical_unit_jsonb_indices).
 */
export function topUnitsRestParams(
  state: MapState & { variable: string },
  validOn: string,
  lookups: SearchLookups
): URLSearchParams {
  const searchAddress = new URLSearchParams(mapSearchHref(state).split("?")[1]);
  const search = deriveStateFromUrl(searchAddress, lookups.externalIdentTypes, lookups.statDefinitions);
  const params = searchFilterApiParams({
    query: search._initialQuery,
    filters: search._initialFilters,
    validOn,
    ...lookups,
  });
  params.set("select", "unit_type,unit_id,name,stats_summary");
  params.append(`stats_summary->${state.variable}->sum`, "not.is.null");
  const order = searchOrderApiParam(search._initialSorting, lookups.externalIdentTypes, lookups.statDefinitions);
  if (order) params.set("order", order);
  params.set("limit", String(TOP_UNITS));
  return params;
}

/** The units of a Top Units request (topUnitsRestParams). */
export async function readTopUnits(params: URLSearchParams): Promise<TopUnit[]> {
  const response = await fetchWithAuthRefresh(`/rest/statistical_unit?${params}`, {
    headers: { Accept: "application/json" },
  });
  if (!response.ok) throw new Error(`${response.status} ${(await response.text()).slice(0, 300)}`);
  return (await response.json()) as TopUnit[];
}
