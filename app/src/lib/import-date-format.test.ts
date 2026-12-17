import { dateFormatChoices, dateFormatLabel, startsInAdvanced } from "./import-date-format";

describe("dateFormatLabel", () => {
  it("names each form in words with 17 August 2010 as example", () => {
    expect(dateFormatChoices.map((c) => dateFormatLabel(c))).toEqual([
      "year-month-day, like 2010-08-17",
      "day.month.year, like 17.08.2010",
      "day/month/year, like 17/08/2010",
      "month/day/year, like 08/17/2010",
    ]);
  });
});

describe("startsInAdvanced", () => {
  const definition = { empty_cells: "patch", strategy: "insert_or_update", date_format: "YYYY-MM-DD" } as const;
  it("starts in Simple when the job answers as its definition", () => {
    expect(startsInAdvanced({ ...definition }, definition)).toBe(false);
  });
  it("starts in Advanced when the job's date format differs from the definition's", () => {
    expect(startsInAdvanced({ ...definition, date_format: "DD.MM.YYYY" }, definition)).toBe(true);
  });
  it("starts in Advanced when the job's empty cells or strategy differ", () => {
    expect(startsInAdvanced({ ...definition, empty_cells: "upsert" }, definition)).toBe(true);
    expect(startsInAdvanced({ ...definition, strategy: "update_only" }, definition)).toBe(true);
  });
  it("starts in Simple before the job or definition is loaded", () => {
    expect(startsInAdvanced(null, definition)).toBe(false);
    expect(startsInAdvanced(definition, null)).toBe(false);
  });
});
