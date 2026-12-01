"use client";
import { InfoPopover } from "@/components/info-popover";
import type { TimeFrameGroup } from "@/lib/time-frame";

/**
 * A frame group's heading with the (i) that explains it, both read from
 * public.time_frame (group, group_explanation). Used by the frame menu, the
 * import pages, the edit form and the command palette.
 */
export function TimeFrameGroupHeading({ group }: { readonly group: Pick<TimeFrameGroup, "group" | "group_explanation"> }) {
  return (
    <span className="inline-flex items-center gap-1">
      {group.group}
      <InfoPopover label={`About ${group.group.toLowerCase()}`} title={group.group} data-time-frame-info={group.group}>
        {group.group_explanation}
      </InfoPopover>
    </span>
  );
}
