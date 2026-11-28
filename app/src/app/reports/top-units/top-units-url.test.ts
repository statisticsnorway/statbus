import { pickFilter, readTopUnitsUrl, topUnitsHref, topUnitsSearchHref, topUnitsUrl } from "./top-units-url";

// ppvxg2, owner 2026-11-28 16:38: Top Units keeps its filters in the address in Search's own
// words, so a Drilldown link opens it on the same units and its "Statistical Units" hands them on.
const query = (href: string) => Object.fromEntries(new URLSearchParams(href.split("?")[1]));

describe("Top Units address", () => {
  it("opens on enterprises, largest first, with no filter and no variable chosen yet", () => {
    expect(readTopUnitsUrl(new URLSearchParams(""))).toEqual({
      unitType: "enterprise",
      variable: null,
      order: "desc",
      regionPath: null,
      activityPath: null,
      sectorPath: null,
      legalFormCodes: [],
      statusCodes: [],
      countryIds: [],
    });
  });

  it("reads back every filter it writes", () => {
    const state = {
      unitType: "legal_unit" as const,
      variable: "employees",
      order: "asc" as const,
      regionPath: "39.05",
      activityPath: "C",
      sectorPath: "2100",
      legalFormCodes: ["AS", "ASA"],
      statusCodes: ["active"],
      countryIds: ["215"],
    };
    const href = topUnitsUrl(state);
    expect(href.split("?")[0]).toBe("/reports/top-units");
    expect(readTopUnitsUrl(new URLSearchParams(href.split("?")[1]))).toEqual(state);
  });

  it("links from a Drilldown selection with its unit type, region, activity and variable", () => {
    expect(
      query(topUnitsHref({ unitType: "enterprise", regionPath: "31.03", activityPath: "L", variable: "employees" }))
    ).toEqual({
      unit_type: "enterprise",
      physical_region_path: "31.03",
      primary_activity_category_path: "L",
      variable: "employees",
    });
  });

  it("hands the same units to Search in the order it draws them", () => {
    const state = readTopUnitsUrl(new URLSearchParams("unit_type=enterprise&physical_region_path=03&variable=turnover&order=asc"));
    expect(topUnitsSearchHref(state)).toBe(
      "/search?unit_type=enterprise&physical_region_path=03&order=turnover.asc"
    );
  });
});

describe("pickFilter", () => {
  const base = readTopUnitsUrl(new URLSearchParams("physical_region_path=03&legal_form_code=AS"));

  it("sets a tree filter to the path picked, and lifts it when the same path is picked again", () => {
    expect(pickFilter(base, "activityPath", "C").activityPath).toBe("C");
    expect(pickFilter(base, "regionPath", "39").regionPath).toBe("39");
    expect(pickFilter(base, "regionPath", "03").regionPath).toBeNull();
  });

  it("adds a list value picked, and removes it when picked again, keeping the others", () => {
    expect(pickFilter(base, "legalFormCodes", "ASA").legalFormCodes).toEqual(["AS", "ASA"]);
    expect(pickFilter(base, "legalFormCodes", "AS").legalFormCodes).toEqual([]);
    expect(pickFilter(base, "statusCodes", "active")).toEqual({ ...base, statusCodes: ["active"] });
  });
});
