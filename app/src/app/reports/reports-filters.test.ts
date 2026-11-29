import {
  facetFilterParams,
  filterIds,
  pickFilter,
  readReportsFilters,
  reportsFilterParams,
  reportsSearchHref,
  type ReportsFilters,
} from "./reports-filters";
import { drilldownViewHref, readDrilldownUrl } from "./drilldown/drilldown-url";
import { mapViewHref, readMapUrl } from "./map/map-url";

// c71es0, owner 2026-11-29 19:59, 20:02: Drilldown, Map and Top Units are three views of the same
// units, so they share one filter set in the address, in Search's own words, and the view toggle
// carries it unchanged.
const at = (q: string) => readReportsFilters(new URLSearchParams(q));
const split = (href: string) => {
  const [path, query] = href.split("?");
  return { path, params: new URLSearchParams(query) };
};

const EVERY_FILTER: ReportsFilters = {
  unitType: "legal_unit",
  regionPath: "46.01",
  activityPath: "C.10",
  sectorPath: "innl.a_ikke_fin",
  legalFormCode: "AS",
  statusCode: "active",
  countryId: "167",
};

describe("the shared filters' address", () => {
  it("is every unit of enterprises when the address names none", () => {
    expect(at("")).toEqual({
      unitType: "enterprise",
      regionPath: null,
      activityPath: null,
      sectorPath: null,
      legalFormCode: null,
      statusCode: null,
      countryId: null,
    });
  });

  it("is written in Search's parameter names", () => {
    expect(Object.fromEntries(reportsFilterParams(EVERY_FILTER))).toEqual({
      unit_type: "legal_unit",
      physical_region_path: "46.01",
      primary_activity_category_path: "C.10",
      sector_path: "innl.a_ikke_fin",
      legal_form_code: "AS",
      status_code: "active",
      physical_country: "167",
    });
  });

  it("takes the first value of a list filter from a Search address, and only a country's id", () => {
    expect(
      at("legal_form_code=AS,ASA&status_code=active&physical_country=215,216")
    ).toMatchObject({
      legalFormCode: "AS",
      statusCode: "active",
      countryId: "215",
    });
    expect(at("physical_country=NO").countryId).toBeNull();
  });

  it.each([
    ["drilldown", (f: ReportsFilters) => drilldownViewHref(f, "employees")],
    ["map", (f: ReportsFilters) => mapViewHref("map", f, "employees")],
    ["top", (f: ReportsFilters) => mapViewHref("top", f, "employees")],
  ])(
    "round-trips through the %s view's address, each view reading back the same filters",
    (_, href) => {
      const { path, params } = split(href(EVERY_FILTER));
      expect(readReportsFilters(params)).toEqual(EVERY_FILTER);
      // Each view's own reading of its address holds the same filters.
      const viewState =
        path === "/reports/drilldown"
          ? readDrilldownUrl(params)
          : readMapUrl(params, path);
      expect(viewState).toMatchObject(EVERY_FILTER);
    }
  );

  it("carries what one view measures by to the next: the Drilldown's measure is the Map's variable", () => {
    expect(
      readMapUrl(split(mapViewHref("map", EVERY_FILTER, "turnover")).params)
        .variable
    ).toBe("turnover");
    expect(
      readDrilldownUrl(
        split(drilldownViewHref(EVERY_FILTER, "turnover")).params
      ).measure
    ).toBe("turnover");
    expect(
      readDrilldownUrl(split(drilldownViewHref(EVERY_FILTER, null)).params)
        .measure
    ).toBe("count");
  });

  it("carries the Map's columns and order to Top Units, and only the filters from the Drilldown", () => {
    const top = split(
      mapViewHref("top", EVERY_FILTER, "employees", {
        shown: ["count"],
        order: "asc",
      })
    );
    expect(top.path).toBe("/reports/top-units");
    expect(readMapUrl(top.params, top.path)).toMatchObject({
      view: "top",
      shown: ["count"],
      order: "asc",
    });
    expect(
      readMapUrl(split(mapViewHref("map", EVERY_FILTER, "employees")).params)
    ).toMatchObject({ shown: [], order: "desc" });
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

describe("the units in Search", () => {
  it("names every filter, and the order the view draws its units in", () => {
    expect(
      Object.fromEntries(
        split(reportsSearchHref(EVERY_FILTER, "employees.desc.nullslast"))
          .params
      )
    ).toEqual({
      unit_type: "legal_unit",
      physical_region_path: "46.01",
      primary_activity_category_path: "C.10",
      sector_path: "innl.a_ikke_fin",
      legal_form_code: "AS",
      status_code: "active",
      physical_country: "167",
      order: "employees.desc.nullslast",
    });
  });

  it("names only the unit type for every unit, with no order for the number of units", () => {
    expect(reportsSearchHref(at("unit_type=establishment"))).toBe(
      "/search?unit_type=establishment"
    );
  });
});

describe("the figures' request", () => {
  const lookups = {
    allLegalForms: [{ code: "AS", id: 51 }],
    allStatuses: [{ code: "active", id: 1 }],
  };

  it("asks statistical_unit_facet_drilldown for the branches named, under every filter, by id where it takes ids", () => {
    const ids = filterIds(EVERY_FILTER, lookups)!;
    expect(
      Object.fromEntries(
        facetFilterParams(
          EVERY_FILTER,
          "2026-11-29",
          ids,
          "{region,activity_category}"
        )
      )
    ).toEqual({
      unit_type: "legal_unit",
      valid_on: "2026-11-29",
      facets: "{region,activity_category}",
      region_path: "46.01",
      activity_category_path: "C.10",
      sector_path: "innl.a_ikke_fin",
      legal_form_id: "51",
      status_id: "1",
      country_id: "167",
    });
  });

  it("waits while a code's id is not yet known, rather than ask for more units", () => {
    expect(
      filterIds(EVERY_FILTER, { allLegalForms: [], allStatuses: [] })
    ).toBeNull();
    expect(
      filterIds(at("unit_type=enterprise"), {
        allLegalForms: [],
        allStatuses: [],
      })
    ).toEqual({
      legalFormId: null,
      statusId: null,
    });
  });
});
