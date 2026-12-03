// hzxry8, gvbvh2: a job can be cancelled until it ends, and a cancelled job says who cancelled it and what it wrote.
import {
  canCancelImportJob,
  cancelImportJobQuestion,
  cancelledJobText,
} from "./cancel-job";

describe("cancelling an import job", () => {
  it("a running or waiting job can be cancelled, an ended one cannot", () => {
    expect(canCancelImportJob("waiting_for_upload")).toBe(true);
    expect(canCancelImportJob("analysing_data")).toBe(true);
    expect(canCancelImportJob("waiting_for_review")).toBe(true);
    expect(canCancelImportJob("processing_data")).toBe(true);
    expect(canCancelImportJob("finished")).toBe(false);
    expect(canCancelImportJob("failed")).toBe(false);
    expect(canCancelImportJob("stopped")).toBe(false);
  });

  it("the question says what cancelling keeps and that cloning runs it again", () => {
    expect(cancelImportJobQuestion("processing_data")).toBe(
      "Cancel this import now? The batch being written is rolled back; the rows already imported stay. Cancelling is final: to run it again, clone the job."
    );
    expect(cancelImportJobQuestion("analysing_data")).toBe(
      "Cancel this import now? Nothing has been imported yet, so nothing is written. Cancelling is final: to run it again, clone the job."
    );
  });

  it("a cancelled job names who cancelled it and the rows it imported", () => {
    expect(cancelledJobText("Ada", 4000)).toBe(
      `Cancelled by Ada, ${(4000).toLocaleString("nb-NO")} rows imported`
    );
    expect(cancelledJobText(null, null)).toBe(
      "Cancelled by a deleted user, 0 rows imported"
    );
  });
});
