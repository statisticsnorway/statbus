import { reportingOf, valueOf, type Figures } from "./measures";

// ppvxg2: a measure's figure is read from the Drilldown's own answer (statistical_unit_facet_drilldown).
// "count" is the number of units; a variable is its merged sum, and its reporting units its count.
const oslo: Figures = {
  count: 188463,
  stats_summary: {
    type: "stats_agg",
    employees: { sum: 888635, count: 11846, mean: 75.02, type: "int_agg" },
  },
} as unknown as Figures;

describe("valueOf", () => {
  it("gives the number of units for count, the variable's sum for a variable, and 0 for a variable no unit reports", () => {
    expect({
      count: valueOf(oslo, "count"),
      employees: valueOf(oslo, "employees"),
      turnover: valueOf(oslo, "turnover"),
    }).toEqual({ count: 188463, employees: 888635, turnover: 0 });
  });

  it("gives 0 units for figures without a count or a summary", () => {
    const empty = { count: null, stats_summary: null } as unknown as Figures;
    expect({
      count: valueOf(empty, "count"),
      employees: valueOf(empty, "employees"),
    }).toEqual({
      count: 0,
      employees: 0,
    });
  });
});

describe("reportingOf", () => {
  it("gives no reporting figure for count, the units reporting a variable, and 0 for a variable no unit reports", () => {
    expect({
      count: reportingOf(oslo, "count"),
      employees: reportingOf(oslo, "employees"),
      turnover: reportingOf(oslo, "turnover"),
    }).toEqual({ count: undefined, employees: 11846, turnover: 0 });
  });
});
