import { deriveStateFromUrl } from "./derive-state-from-url";

// The order a Search URL names is the order the list opens in: the Drilldown links to Search with
// the units largest first by a variable (ppvxg2), and Search writes its own order back to the URL
// the same way (useSearchUrlSync: `${field}.${direction}`).
describe("deriveStateFromUrl order", () => {
  const sortingOf = (order: string) =>
    deriveStateFromUrl(new URLSearchParams({ order }), [], [])._initialSorting;

  it("reads a descending order with nulls last", () => {
    expect(sortingOf("employees.desc.nullslast")).toEqual({ field: "employees", direction: "desc.nullslast" });
  });

  it("reads an ascending order", () => {
    expect(sortingOf("name.asc")).toEqual({ field: "name", direction: "asc" });
  });
});
