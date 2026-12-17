import { processedText, okRowsLabel, rowCounts } from "./failed-job";

describe("processedText", () => {
  it("says a failed job imported nothing", () => {
    expect(processedText({ state: "failed", total_rows: 2, imported_rows: 0, error_count: 1, import_completed_pct: null })).toBe("Nothing imported");
  });
  it("counts the processable rows of a finished job", () => {
    expect(processedText({ state: "finished", total_rows: 3, imported_rows: 3, error_count: 1, import_completed_pct: 100 })).toBe("2");
  });
  it("counts imported of processable rows while processing", () => {
    expect(processedText({ state: "processing_data", total_rows: 3, imported_rows: 1, error_count: 0, import_completed_pct: 33 })).toBe("1/3");
  });
});

describe("okRowsLabel", () => {
  it("names the rows without errors of a failed job as not imported", () => {
    expect(okRowsLabel("failed")).toBe("not imported");
  });
  it("names them ok in any other job", () => {
    expect(okRowsLabel("finished")).toBe("ok");
    expect(okRowsLabel("waiting_for_review")).toBe("ok");
  });
});

describe("rowCounts", () => {
  it("a failed job counts every row as not imported, none as ok", () => {
    expect(rowCounts({ state: "failed", total_rows: 3, error_count: 0, warning_count: 0 })).toEqual({ ok: 0, notImported: 3, warn: 0, err: 0 });
  });
  it("a failed job keeps its error and warning counts beside the rows not imported", () => {
    expect(rowCounts({ state: "failed", total_rows: 5, error_count: 2, warning_count: 1 })).toEqual({ ok: 0, notImported: 2, warn: 1, err: 2 });
  });
  it("any other job counts rows without errors or warnings as ok", () => {
    expect(rowCounts({ state: "finished", total_rows: 5, error_count: 2, warning_count: 1 })).toEqual({ ok: 2, notImported: 0, warn: 1, err: 2 });
  });
});
