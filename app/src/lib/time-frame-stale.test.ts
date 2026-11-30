import { framesAreStale } from "./time-frame-selection";
import type { TimeFrame } from "./time-frame";

// xhwh8r, owner 2026-11-29 22:49: a tab that gets focus on a later day than its frames were read
// reads them again, when it shows a frame that moves with the day (live or previous); otherwise
// nothing is read.
const frame = (kind: TimeFrame["kind"]) =>
  ({ ident: kind, kind }) as unknown as TimeFrame;

describe("framesAreStale", () => {
  it("is true for the live and the previous frame on a later day", () => {
    expect(framesAreStale(frame("live"), "2026-11-29", "2026-11-30")).toBe(
      true
    );
    expect(framesAreStale(frame("relative"), "2026-12-31", "2027-01-01")).toBe(
      true
    );
  });

  it("is false the same day", () => {
    expect(framesAreStale(frame("live"), "2026-11-29", "2026-11-29")).toBe(
      false
    );
  });

  it("is false for a fixed frame, which no day moves", () => {
    expect(framesAreStale(frame("fixed"), "2026-11-29", "2027-01-01")).toBe(
      false
    );
  });

  it("is false before the frames were ever read or while no frame is shown", () => {
    expect(framesAreStale(frame("live"), null, "2026-11-30")).toBe(false);
    expect(framesAreStale(null, "2026-11-29", "2026-11-30")).toBe(false);
  });
});
