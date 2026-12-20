import { canAnalyseImportJobAgain } from "./import-job-analyse-again";

const job = (
  state: Parameters<typeof canAnalyseImportJobAgain>[0]["state"],
  processing_start_at: string | null = null,
  changes_approved_at: string | null = null,
) => ({ state, processing_start_at, changes_approved_at });

describe("canAnalyseImportJobAgain", () => {
  it("offers a job waiting for review, and one whose analysis failed", () => {
    expect(canAnalyseImportJobAgain(job("waiting_for_review"))).toBe(true);
    expect(canAnalyseImportJobAgain(job("failed"))).toBe(true);
  });

  it("does not offer a job approved, processing, processed, rejected, cancelled or failed while processing", () => {
    const offered = (
      ["approved", "processing_data", "finished", "rejected", "stopped", "analysing_data", "waiting_for_upload"] as const
    ).map((s) => canAnalyseImportJobAgain(job(s)));
    expect(offered).toEqual([false, false, false, false, false, false, false]);
    expect(canAnalyseImportJobAgain(job("failed", "2026-12-20T10:00:00Z"))).toBe(false);
    expect(canAnalyseImportJobAgain(job("failed", null, "2026-12-20T10:00:00Z"))).toBe(false);
  });
});
