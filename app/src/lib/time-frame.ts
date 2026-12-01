import type { Enums, Tables } from "@/lib/database.types";

/** A row of public.time_frame: the live frame, a relative frame or a fixed frame. */
export type TimeFrame = Tables<"time_frame">;
export type TimeFrameKind = Enums<"time_frame_kind">;

/**
 * A heading of the frame menu with its frames: public.time_frame's group and
 * group_explanation (see their COMMENT ON), in the view's order.
 */
export interface TimeFrameGroup {
  group: string;
  group_explanation: string;
  frames: TimeFrame[];
}

/**
 * The relative and fixed frames a change over [validFrom, validTo] reaches
 * into, the frames the user is asked about before it is stored. The live frame
 * takes changes without asking. A fixed frame equal to a relative frame is
 * named once, under the relative frame. validTo null or "infinity" is open-ended.
 * Dates are ISO yyyy-mm-dd, valid_to inclusive.
 */
export function framesNeedingConfirmation(
  frames: readonly TimeFrame[],
  validFrom: string | null | undefined,
  validTo: string | null | undefined
): TimeFrame[] {
  if (!validFrom) return [];
  const end = !validTo || validTo === "infinity" ? "infinity" : validTo;
  const startsBy = (a: string, b: string) => b === "infinity" || a <= b;
  return frames.filter(
    (f) =>
      (f.kind === "relative" || f.kind === "fixed") &&
      !f.equals_frame_ident &&
      f.valid_from != null &&
      f.valid_to != null &&
      startsBy(f.valid_from, end) &&
      startsBy(validFrom, f.valid_to)
  );
}

/**
 * The frames grouped by public.time_frame's group, in the view's order
 * (Relative frames, then Fixed frames, newest first). The menu is for looking
 * at data, so `forMenu` leaves out a fixed frame that shows the same year as a
 * relative frame today (equals_frame_ident set: Fixed frame (2025) while
 * Previous frame is 2025). Import pages list every frame, because a job on
 * Previous frame follows the calendar and a job on Fixed frame (2025) does not.
 */
export function groupTimeFrames(
  frames: readonly TimeFrame[],
  { forMenu }: { forMenu: boolean }
): TimeFrameGroup[] {
  const shown = forMenu ? frames.filter((f) => !f.equals_frame_ident) : frames;
  const groups: TimeFrameGroup[] = [];
  for (const frame of shown) {
    const group = frame.group ?? "";
    const last = groups[groups.length - 1];
    if (last?.group === group) last.frames.push(frame);
    else groups.push({ group, group_explanation: frame.group_explanation ?? "", frames: [frame] });
  }
  return groups;
}
