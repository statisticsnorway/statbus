import { drilldownSearchHref } from "./search-link";

// ppvxg2: every way from the Drilldown to Search uses this one address: the selection's region and
// activity, its unit type, and the order the Drilldown's units are drawn in when a variable is shown.
const params = (href: string) => {
  const [path, query] = href.split("?");
  return { path, query: Object.fromEntries(new URLSearchParams(query)) };
};

describe("drilldownSearchHref", () => {
  it("names the region, the activity, the unit type and the order", () => {
    expect(
      params(
        drilldownSearchHref({
          regionPath: "03.01",
          activityPath: "L.68",
          unitType: "enterprise",
          order: "employees.desc.nullslast",
        })
      )
    ).toEqual({
      path: "/search",
      query: {
        physical_region_path: "03.01",
        primary_activity_category_path: "L.68",
        unit_type: "enterprise",
        order: "employees.desc.nullslast",
      },
    });
  });

  it("names only the unit type for the whole country and every activity, with no order for the number of units", () => {
    expect(
      drilldownSearchHref({
        regionPath: null,
        activityPath: null,
        unitType: "legal_unit",
      })
    ).toBe("/search?unit_type=legal_unit");
  });

  it("names the region alone when no activity is selected, and an ascending order as given", () => {
    expect(
      params(
        drilldownSearchHref({
          regionPath: "46",
          activityPath: null,
          unitType: "establishment",
          order: "employees.asc",
        })
      )
    ).toEqual({
      path: "/search",
      query: {
        physical_region_path: "46",
        unit_type: "establishment",
        order: "employees.asc",
      },
    });
  });
});
