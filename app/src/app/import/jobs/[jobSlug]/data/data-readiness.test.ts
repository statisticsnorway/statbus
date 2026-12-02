import { dataNotReadyMessage, isTableNotLoadedYet } from "./data-readiness";

describe("dataNotReadyMessage", () => {
  it("says the job waits for the worker once its file is uploaded", () => {
    expect(dataNotReadyMessage("upload_completed")).toBe(
      "Uploaded. Waiting for the import worker, which may be finishing other jobs first."
    );
  });

  it("says the job reads its rows while preparing", () => {
    expect(dataNotReadyMessage("preparing_data")).toBe("Reading the uploaded rows into the job.");
  });

  it("gives no message once the data table holds the job's rows", () => {
    for (const state of ["analysing_data", "waiting_for_review", "approved", "processing_data", "finished", "rejected", "failed"] as const) {
      expect(dataNotReadyMessage(state)).toBeNull();
    }
  });

  it("gives no message for a job waiting for its file, or before the job is loaded", () => {
    expect(dataNotReadyMessage("waiting_for_upload")).toBeNull();
    expect(dataNotReadyMessage(undefined)).toBeNull();
  });
});

describe("isTableNotLoadedYet", () => {
  it("is the REST API's table-not-in-schema-cache error", () => {
    expect(isTableNotLoadedYet({ code: "PGRST205", message: "Could not find the table" })).toBe(true);
  });

  it("is no other error", () => {
    expect(isTableNotLoadedYet({ code: "42501", message: "permission denied" })).toBe(false);
    expect(isTableNotLoadedYet(new Error("network"))).toBe(false);
    expect(isTableNotLoadedYet(null)).toBe(false);
  });
});
