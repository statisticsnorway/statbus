import {
  mapHref,
  mapSearchHref,
  mapUrl,
  pickFilter,
  readMapUrl,
  regionFacetParams,
  type MapState,
} from "./map-url";

// ppvxg2, owner 2026-11-28 21:07: Reports → Map keeps its filters in the address in Search's own
// words, so other pages link here with filters set and "Statistical Units" hands the units on.
const query = (href: string) => Object.fromEntries(new URLSearchParams(href.split("?")[1]));
const at = (q: string) => readMapUrl(new URLSearchParams(q));

describe("Reports Map address", () => {
  it("opens on enterprises on the map, largest first, with no filter and no variable yet", () => {
    expect(at("")).toEqual({
      unitType: "enterprise",
      view: "map",
      variable: null,
      shown: [],
      order: "desc",
      regionPath: null,
      activityPath: null,
      sectorPath: null,
      legalFormCode: null,
      statusCode: null,
      countryId: null,
    });
  });

  it("reads back every choice it writes", () => {
    const state: MapState = {
      unitType: "legal_unit",
      view: "top",
      variable: "employees",
      shown: ["count", "turnover"],
      order: "asc",
      regionPath: "39.05",
      activityPath: "C",
      sectorPath: "2100",
      legalFormCode: "AS",
      statusCode: "active",
      countryId: "215",
    };
    const href = mapUrl(state);
    // Top Units is its own page (c71es0, owner 2026-11-29 19:20); the path carries the view.
    expect(href.split("?")[0]).toBe("/reports/top-units");
    expect(readMapUrl(new URLSearchParams(href.split("?")[1]), href.split("?")[0])).toEqual(state);
    const asMap = mapUrl({ ...state, view: "map" });
    expect(asMap.split("?")[0]).toBe("/reports/map");
    expect(readMapUrl(new URLSearchParams(asMap.split("?")[1]), asMap.split("?")[0])).toEqual({ ...state, view: "map" });
  });

  it("still reads an old ?view=top address on the Map as Top Units", () => {
    expect(at("view=top&unit_type=enterprise").view).toBe("top");
  });

  it("takes the first value of a list filter from a Search address", () => {
    expect(at("legal_form_code=AS,ASA&status_code=active&physical_country=215,216")).toMatchObject({
      legalFormCode: "AS",
      statusCode: "active",
      countryId: "215",
    });
  });

  it("links from a Drilldown selection to the map with its unit type, region, activity and variable", () => {
    expect(query(mapHref({ unitType: "enterprise", regionPath: "31.03", activityPath: "L", variable: "employees" }))).toEqual({
      unit_type: "enterprise",
      physical_region_path: "31.03",
      primary_activity_category_path: "L",
      variable: "employees",
    });
  });

  it("hands the same units to Search in the order the top units are drawn", () => {
    expect(mapSearchHref(at("physical_region_path=03&variable=turnover&order=asc"))).toBe(
      "/search?unit_type=enterprise&physical_region_path=03&order=turnover.asc"
    );
    expect(mapSearchHref(at("variable=count"))).toBe("/search?unit_type=enterprise");
  });
});

describe("pickFilter", () => {
  it("sets a filter to the value picked, and lifts it when the same value is picked again", () => {
    const base = at("physical_region_path=03&legal_form_code=AS");
    expect(pickFilter(base, "activityPath", "C").activityPath).toBe("C");
    expect(pickFilter(base, "regionPath", "03").regionPath).toBeNull();
    expect(pickFilter(base, "legalFormCode", "ASA").legalFormCode).toBe("ASA");
    expect(pickFilter(base, "legalFormCode", "AS").legalFormCode).toBeNull();
  });
});

describe("the filters sent", () => {
  const state = at("unit_type=establishment&physical_region_path=03&primary_activity_category_path=C&sector_path=2100&legal_form_code=AS&status_code=active&physical_country=215");

  it("asks the drilldown function for the region branch under every filter, by id where it takes ids", () => {
    expect(Object.fromEntries(regionFacetParams(state, "2026-11-28", { legalFormId: 7, statusId: 1 }))).toEqual({
      unit_type: "establishment",
      valid_on: "2026-11-28",
      facets: "{region}",
      region_path: "03",
      activity_category_path: "C",
      sector_path: "2100",
      legal_form_id: "7",
      status_id: "1",
      country_id: "215",
    });
  });
});
