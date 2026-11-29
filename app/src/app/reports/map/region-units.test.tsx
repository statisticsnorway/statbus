import { regionUnitColumns } from "./region-units";

jest.mock("@/atoms/base-data", () => ({ useBaseData: () => ({}) }));
jest.mock("@/atoms/search", () => {
  const { atom: makeAtom } = jest.requireActual("jotai");
  return { searchPageDataAtom: makeAtom({ allDataSources: [] }) };
});
jest.mock("./read-top-units", () => ({ readTopUnits: jest.fn(), topUnitsRestParams: jest.fn(), TOP_UNITS: 15 }));

const count = { key: "count", label: "Count" };
const employees = { key: "employees", label: "Employees" };
const turnover = { key: "turnover", label: "Turnover" };

// ppvxg2, owner 2026-11-29 09:36: a region with no regions below lists its largest units under the
// map table's own columns, ordered by a variable, since a single unit has no count.
describe("regionUnitColumns", () => {
  it("orders by the first shown variable and keeps the table's columns", () => {
    expect(regionUnitColumns([count, employees, turnover], employees)).toEqual({ by: employees, columns: [count, employees, turnover] });
    expect(regionUnitColumns([turnover, employees], employees)).toEqual({ by: turnover, columns: [turnover, employees] });
  });

  it("with only the count shown, orders by the first variable and adds its column", () => {
    expect(regionUnitColumns([count], employees)).toEqual({ by: employees, columns: [count, employees] });
  });
});
