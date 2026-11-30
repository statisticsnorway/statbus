import type { Figures } from "@/app/reports/drilldown/measures";
import { spiderPoints } from "./spider-points";

const measures = [
  { key: "count", label: "Count" },
  { key: "employees", label: "Employees" },
  { key: "turnover", label: "Turnover" },
];
const figures = (count: number, employees: number, turnover?: number): Figures => ({
  count,
  stats_summary: {
    employees: { sum: employees, count },
    ...(turnover === undefined ? {} : { turnover: { sum: turnover, count } }),
  } as unknown as Figures["stats_summary"],
});

// ppvxg2, owner 2026-11-29 09:34: with several measures shown, each circle has a leg per measure,
// and each pill says what the table's row says for that region.
describe("spiderPoints", () => {
  it("gives each placed subregion its figure for every shown measure, sized by the primary", () => {
    const points = spiderPoints({
      placed: [
        { path: "32.01", name: "Bærum", coordinates: [10.5, 59.9] },
        { path: "32.03", name: "Asker", coordinates: [10.4, 59.8] },
        { path: "32.99", name: "Not read yet", coordinates: [10, 60] },
      ],
      parts: [
        { path: "32.01", ...figures(4981, 10765) },
        { path: "32.03", ...figures(3113, 1227, 50) },
      ],
      selection: figures(17189, 17785),
      isLeaf: false,
      measures,
    });
    expect(points).toEqual([
      { path: "32.01", name: "Bærum", total: 4981, coordinates: [10.5, 59.9], values: { count: 4981, employees: 10765, turnover: 0 } },
      { path: "32.03", name: "Asker", total: 3113, coordinates: [10.4, 59.8], values: { count: 3113, employees: 1227, turnover: 50 } },
    ]);
  });

  // Owner 2026-11-29 10:31 (Kongsvinger): a region with no regions below draws one circle, the
  // selection itself, and its legs carry the selection's figures.
  it("gives the lowest level's one circle the selection's own figures", () => {
    const points = spiderPoints({
      placed: [{ path: "34.01", name: "Kongsvinger", coordinates: [12, 60.2] }],
      parts: [],
      selection: figures(3306, 6626, 0),
      isLeaf: true,
      measures,
    });
    expect(points).toEqual([
      { path: "34.01", name: "Kongsvinger", total: 1, coordinates: [12, 60.2], values: { count: 3306, employees: 6626, turnover: 0 } },
    ]);
  });
});
