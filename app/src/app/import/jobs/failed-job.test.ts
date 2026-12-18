import { processedText, processedBar, okRowsLabel, rowCounts } from "./failed-job";

describe("processedText", () => {
  it("counts 0 for a failed job that imported nothing", () => {
    expect(processedText({ state: "failed", total_rows: 2, imported_rows: 0, error_count: 1, import_completed_pct: null })).toBe("0");
  });
  it("counts the earlier batches' rows of a job that failed while processing", () => {
    expect(processedText({ state: "failed", total_rows: 3000, imported_rows: 2000, error_count: 0, import_completed_pct: 66 })).toBe("2\u00a0000");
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

describe("processedBar", () => {
  it("is red and empty for a failed job that imported nothing", () => {
    expect(processedBar({ state: "failed", total_rows: 2, imported_rows: 0, error_count: 1, import_completed_pct: null })).toEqual({ value: 0, failed: true });
  });
  it("is red and fills with the rows imported before processing failed", () => {
    expect(processedBar({ state: "failed", total_rows: 4, imported_rows: 1, error_count: 0, import_completed_pct: 25 })).toEqual({ value: 25, failed: true });
  });
  it("is the regular bar of a finished job", () => {
    expect(processedBar({ state: "finished", total_rows: 3, imported_rows: 3, error_count: 0, import_completed_pct: 100 })).toEqual({ value: 100, failed: false });
  });
  it("is absent before processing", () => {
    expect(processedBar({ state: "analysing_data", total_rows: 3, imported_rows: 0, error_count: 0, import_completed_pct: null })).toBeNull();
  });
});
