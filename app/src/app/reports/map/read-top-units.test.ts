import { createStore } from "jotai";
import type { Tables } from "@/lib/database.types";

// Search's list reads its lookups and time frame from these atoms; the test sets them as a page
// would have them, with one statistic, employees.
const statDefinitions = [{ code: "employees", name: "Employees", type: "int" }] as Tables<"stat_definition_enabled">[];
jest.mock("@/atoms/app", () => {
  const { atom: makeAtom } = jest.requireActual("jotai");
  return { searchStateInitializedAtom: makeAtom(true) };
});
jest.mock("@/atoms/rest-client", () => {
  const { atom: makeAtom } = jest.requireActual("jotai");
  return { restClientAtom: makeAtom(null) };
});
jest.mock("@/atoms/base-data", () => {
  const { atom: makeAtom } = jest.requireActual("jotai");
  return {
    externalIdentTypesAtom: makeAtom([]),
    selectedTimeFrameAtom: makeAtom({ valid_on: "2026-11-28" }),
    statDefinitionsAtom: makeAtom([{ code: "employees", name: "Employees", type: "int" }]),
    useBaseData: () => ({}),
    baseDataAtom: makeAtom({}),
  };
});
jest.mock("@/app/search/search-requests", () => ({
  getStatisticalUnitsData: jest.fn(),
  getStatisticalUnitsExactCount: jest.fn(),
}));
jest.mock("@/context/RestClientStore", () => ({ fetchWithAuthRefresh: jest.fn() }));

import { fetchWithAuthRefresh } from "@/context/RestClientStore";
import { derivedApiSearchParamsAtom, filtersAtom, queryAtom, sortingAtom } from "@/atoms/search";
import { deriveStateFromUrl } from "@/app/search/derive-state-from-url";
import { readTopUnits, TOP_UNITS, topUnitsRestParams } from "./read-top-units";
import { mapSearchHref, readMapUrl } from "./map-url";

const fetchMock = fetchWithAuthRefresh as jest.MockedFunction<typeof fetchWithAuthRefresh>;
const lookups = { externalIdentTypes: [], statDefinitions, allDataSources: [] };
const stateAt = (query: string, variable = "employees") => ({ ...readMapUrl(new URLSearchParams(query)), variable });

/** The request Search's list sends for an address, as the list page builds it from its atoms. */
function searchListRequest(searchHref: string): URLSearchParams {
  const search = deriveStateFromUrl(new URLSearchParams(searchHref.split("?")[1]), [], statDefinitions);
  const store = createStore();
  store.set(queryAtom, search._initialQuery);
  store.set(filtersAtom, search._initialFilters);
  store.set(sortingAtom, search._initialSorting);
  return new URLSearchParams(store.get(derivedApiSearchParamsAtom));
}

// ppvxg2, owner 2026-11-28 21:34: Top Units is the first page of the Search that "Statistical
// Units" opens, translated by Search's own code, so its bars are that list's first rows and it
// reads the same statistic index.
describe("topUnitsRestParams", () => {
  it.each([
    ["the whole country, largest first", "unit_type=enterprise"],
    [
      "every filter, smallest first",
      "unit_type=establishment&physical_region_path=03.01&primary_activity_category_path=L.68&sector_path=2100&legal_form_code=AS&status_code=active&physical_country=215&order=asc",
    ],
  ])("is Search's own first page for %s, of the units reporting the variable", (_, query) => {
    const state = stateAt(query);
    const expected = searchListRequest(mapSearchHref(state));
    expected.delete("offset");
    expected.set("select", "unit_type,unit_id,name,stats_summary");
    expected.append("stats_summary->employees->sum", "not.is.null");
    expected.set("limit", String(TOP_UNITS));
    expect([...topUnitsRestParams(state, "2026-11-28", lookups)].sort()).toEqual([...expected].sort());
  });

  it("reads the whole country's largest reporting units by the variable's index order", () => {
    expect(Object.fromEntries(topUnitsRestParams(stateAt("unit_type=enterprise"), "2026-11-28", lookups))).toEqual({
      unit_type: "in.(enterprise)",
      existence_from: "lte.2026-11-28",
      existence_until: "gt.2026-11-28",
      select: "unit_type,unit_id,name,stats_summary",
      "stats_summary->employees->sum": "not.is.null",
      order: "stats_summary->employees->sum.desc.nullslast,unit_type.asc,unit_id.asc",
      limit: "15",
    });
    expect(TOP_UNITS).toBe(15);
  });
});

describe("readTopUnits", () => {
  it("reads the request from /rest/statistical_unit", async () => {
    const units = [{ unit_type: "enterprise", unit_id: 7, name: "Equinor", stats_summary: { employees: { sum: 21000, count: 1 } } }];
    fetchMock.mockReset();
    fetchMock.mockResolvedValue(new Response(JSON.stringify(units), { status: 200 }));
    const params = topUnitsRestParams(stateAt("unit_type=enterprise"), "2026-11-28", lookups);
    expect(await readTopUnits(params)).toEqual(units);
    expect(String(fetchMock.mock.calls[0][0])).toBe(`/rest/statistical_unit?${params}`);
  });

  it("fails with the server's status and message when the read is refused", async () => {
    fetchMock.mockReset();
    fetchMock.mockResolvedValue(new Response("permission denied for table statistical_unit", { status: 403 }));
    await expect(readTopUnits(new URLSearchParams())).rejects.toThrow("403 permission denied for table statistical_unit");
  });
});
