import { drilldownUrl, readDrilldownUrl, type DrilldownUrlState } from "./drilldown-url";

// ppvxg2, owner 2026-11-28 16:55: the Drilldown keeps its state in the address, so Back steps
// back through the drill and a link opens the same view.
const at = (query: string) => readDrilldownUrl(new URLSearchParams(query));

describe("readDrilldownUrl", () => {
  it("opens on enterprises, the whole country and the number of units", () => {
    expect(at("")).toEqual({
      unitType: "enterprise",
      regionPath: null,
      activityPath: null,
      measure: "count",
      shown: ["count"],
    });
  });

  it("reads the unit type, region, activity and measures in Search's words", () => {
    expect(
      at("unit_type=legal_unit&physical_region_path=39.05&primary_activity_category_path=L.68&measure=employees&shown=employees,count")
    ).toEqual({
      unitType: "legal_unit",
      regionPath: "39.05",
      activityPath: "L.68",
      measure: "employees",
      shown: ["employees", "count"],
    });
  });

  it("falls back to enterprises for an unknown unit type and puts the measure among those shown", () => {
    expect(at("unit_type=planet&measure=turnover")).toMatchObject({
      unitType: "enterprise",
      measure: "turnover",
      shown: ["turnover"],
    });
  });
});

describe("drilldownUrl", () => {
  const state: DrilldownUrlState = {
    unitType: "enterprise",
    regionPath: null,
    activityPath: null,
    measure: "count",
    shown: ["count"],
  };

  it("leaves the defaults out", () => {
    expect(drilldownUrl("/reports/drilldown", state)).toBe("/reports/drilldown");
  });

  it("writes every choice, and reads back the state it wrote", () => {
    const chosen: DrilldownUrlState = {
      unitType: "establishment",
      regionPath: "03.01",
      activityPath: "C",
      measure: "employees",
      shown: ["employees", "turnover"],
    };
    const url = drilldownUrl("/reports/drilldown", chosen);
    expect(url).toBe(
      "/reports/drilldown?unit_type=establishment&physical_region_path=03.01&primary_activity_category_path=C&measure=employees&shown=employees%2Cturnover"
    );
    expect(readDrilldownUrl(new URLSearchParams(url.split("?")[1]))).toEqual(chosen);
  });
});
