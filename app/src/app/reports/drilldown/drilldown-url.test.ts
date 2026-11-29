import { drilldownUrl, readDrilldownUrl, type DrilldownUrlState } from "./drilldown-url";
import { NO_FILTERS } from "@/app/reports/reports-filters";

// ppvxg2, owner 2026-11-28 16:55: the Drilldown keeps its state in the address, so Back steps
// back through the drill and a link opens the same view. Its filters are the Insight reports'
// shared ones (c71es0, reports-filters.test.ts); here, what the Drilldown adds: the measure.
const at = (query: string) => readDrilldownUrl(new URLSearchParams(query));

describe("readDrilldownUrl", () => {
  it("opens on enterprises, the whole country and the number of units", () => {
    expect(at("")).toEqual({ unitType: "enterprise", ...NO_FILTERS, measure: "count" });
  });

  it("reads the unit type, region, activity and measure in Search's words", () => {
    expect(at("unit_type=legal_unit&physical_region_path=39.05&primary_activity_category_path=L.68&measure=employees")).toEqual({
      unitType: "legal_unit",
      ...NO_FILTERS,
      regionPath: "39.05",
      activityPath: "L.68",
      measure: "employees",
    });
  });

  it("falls back to enterprises for an unknown unit type", () => {
    expect(at("unit_type=planet&measure=turnover")).toMatchObject({ unitType: "enterprise", measure: "turnover" });
  });
});

describe("drilldownUrl", () => {
  it("names the unit type, as every Insight view does, and leaves the number of units out", () => {
    expect(drilldownUrl("/reports/drilldown", { unitType: "enterprise", ...NO_FILTERS, measure: "count" })).toBe(
      "/reports/drilldown?unit_type=enterprise"
    );
  });

  it("writes every choice, and reads back the state it wrote", () => {
    const chosen: DrilldownUrlState = {
      unitType: "establishment",
      ...NO_FILTERS,
      regionPath: "03.01",
      activityPath: "C",
      statusCode: "active",
      measure: "employees",
    };
    const url = drilldownUrl("/reports/drilldown", chosen);
    expect(url).toBe(
      "/reports/drilldown?unit_type=establishment&physical_region_path=03.01&primary_activity_category_path=C&status_code=active&measure=employees"
    );
    expect(readDrilldownUrl(new URLSearchParams(url.split("?")[1]))).toEqual(chosen);
  });
});
