import {
  parseProcessingFailure,
  processingFailureMessage,
  type ProcessingFailure,
} from "./ProcessingFailure";

// gwn5mm: a processing failure is stored once on the job (import_job.error.processing_failed); the
// page says where it stopped, what was imported and what was not, and that it is a StatBus fault.
const failure: ProcessingFailure = {
  step: "contact",
  batch_seq: 2,
  batch_count: 3,
  first_row_id: 1001,
  last_row_id: 2000,
  imported_rows: 1000,
  message: "Test refuses contacts",
  sqlstate: "P0001",
  detail: null,
  context: "PL/pgSQL function ...",
};

describe("processing failure", () => {
  it("reads the failure from the job's error", () => {
    expect(
      parseProcessingFailure(JSON.stringify({ processing_failed: failure }))
    ).toEqual(failure);
    expect(parseProcessingFailure('{"process_contact_error": "x"}')).toBeNull();
    expect(parseProcessingFailure(null)).toBeNull();
  });

  it("says where processing stopped and which rows were imported", () => {
    expect(processingFailureMessage(failure, 3000)).toBe(
      "Processing stopped in batch 2 of 3 (rows 1001-2000), at the contact step. " +
        "Rows 1-1000 were imported; rows 1001-3000 were not. " +
        "This is a fault in StatBus, not in your file: please report it with the details below."
    );
  });

  it("says nothing was imported when the first batch stops", () => {
    expect(
      processingFailureMessage(
        { ...failure, batch_seq: 1, first_row_id: 1, last_row_id: 68, imported_rows: 0 },
        68
      )
    ).toBe(
      "Processing stopped in batch 1 of 3 (rows 1-68), at the contact step. Nothing was imported. " +
        "This is a fault in StatBus, not in your file: please report it with the details below."
    );
  });
});
