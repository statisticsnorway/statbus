// hzxry8: a job can be stopped until it ends, and a stopped job says who stopped it and what it wrote.
import {
  canStopImportJob,
  stopImportJobQuestion,
  stoppedJobText,
} from "./stop-job";

describe("stopping an import job", () => {
  it("a running or waiting job can be stopped, an ended one cannot", () => {
    expect(canStopImportJob("waiting_for_upload")).toBe(true);
    expect(canStopImportJob("analysing_data")).toBe(true);
    expect(canStopImportJob("processing_data")).toBe(true);
    expect(canStopImportJob("finished")).toBe(false);
    expect(canStopImportJob("failed")).toBe(false);
    expect(canStopImportJob("stopped")).toBe(false);
  });

  it("the question says what stays", () => {
    expect(stopImportJobQuestion("processing_data")).toBe(
      "Stop this import now? The batch being written is rolled back; the rows already imported stay."
    );
    expect(stopImportJobQuestion("analysing_data")).toBe(
      "Stop this import now? Nothing has been imported yet, so nothing is written."
    );
  });

  it("a stopped job names who stopped it and the rows it imported", () => {
    expect(stoppedJobText("Ada", 4000)).toBe(
      `Stopped by Ada, ${(4000).toLocaleString("nb-NO")} rows imported`
    );
    expect(stoppedJobText(null, null)).toBe(
      "Stopped by a deleted user, 0 rows imported"
    );
  });
});
