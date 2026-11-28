import { unitOrderParam } from "./region-units";

// ppvxg2: a variable order in Search's own words, so a link to Search opens its list in the order
// the Reports draw the units.
describe("unitOrderParam", () => {
  it("orders largest first with units lacking the variable last, and smallest first plainly", () => {
    expect({
      desc: unitOrderParam("employees", "desc"),
      asc: unitOrderParam("employees", "asc"),
    }).toEqual({
      desc: "employees.desc.nullslast",
      asc: "employees.asc",
    });
  });
});
