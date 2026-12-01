"use client";
import { CalendarClock, Check } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";
import { cn } from "@/lib/utils";
import {
  Command,
  CommandEmpty,
  CommandGroup,
  CommandInput,
  CommandItem,
  CommandList,
} from "@/components/ui/command";
import { useTimeFrame } from "@/atoms/app-derived";
import { useState } from "react";
import { useSetAtom } from "jotai";
import { groupTimeFrames } from "@/lib/time-frame";
import { TimeFrameGroupHeading } from "@/components/time-frame-group-heading";
import { refreshStaleTimeFramesAtom } from "@/atoms/base-data";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";

/** The frame menu: the live frame, the relative frames and the fixed frames (lib/time-frame.ts). */
export default function TimeFrameSelector({
  className,
  title = "Select time frame",
}: {
  readonly className?: string;
  readonly title?: string;
}) {
  const { selectedTimeFrame, setSelectedTimeFrame, timeFrames } = useTimeFrame();
  const [isPopoverOpen, setIsPopoverOpen] = useState(false);
  const groups = groupTimeFrames(timeFrames, { forMenu: true });

  // A tab coming back after the day has passed reads its frames again when the frame it shows
  // moves with the day (refreshStaleTimeFramesAtom, owner 2026-11-29 22:49), so the live frame
  // shows today. The button is in every signed-in page's header, so every such tab listens.
  const refreshStaleTimeFrames = useSetAtom(refreshStaleTimeFramesAtom);
  useGuardedEffect(
    () => {
      const onFocus = () => {
        if (document.visibilityState === "visible") refreshStaleTimeFrames();
      };
      window.addEventListener("focus", onFocus);
      document.addEventListener("visibilitychange", onFocus);
      return () => {
        window.removeEventListener("focus", onFocus);
        document.removeEventListener("visibilitychange", onFocus);
      };
    },
    [refreshStaleTimeFrames],
    "TimeFrameSelector:refreshStaleOnFocus"
  );

  return (
    <Popover open={isPopoverOpen} onOpenChange={setIsPopoverOpen}>
      <PopoverTrigger asChild onClick={() => setIsPopoverOpen(!isPopoverOpen)}>
        <Button
          variant="outline"
          className={cn(
            "space-x-2 border-dashed bg-transparent",
            className
          )}
          data-time-frame-ident={selectedTimeFrame?.ident ?? undefined}
          data-time-frame-valid-on={selectedTimeFrame?.valid_on ?? undefined}
        >
          <CalendarClock className="mr-2 h-4 w-4" />
          {selectedTimeFrame?.name ?? title}
        </Button>
      </PopoverTrigger>
      <PopoverContent
        className="w-auto max-w-[350px] p-0 md:max-w-[500px]"
        align="start"
      >
        <Command>
          <CommandInput placeholder={title} />
          <CommandList>
            <CommandEmpty>No results found.</CommandEmpty>
            {groups.map((group) => (
              <CommandGroup key={group.group} heading={<TimeFrameGroupHeading group={group} />}>
                {group.frames.map((timeFrame) => {
                  const isSelected = selectedTimeFrame?.ident === timeFrame.ident;
                  return (
                    <CommandItem
                      key={timeFrame.ident!}
                      value={`${timeFrame.name} ${timeFrame.ident}`}
                      onSelect={() => {
                        setSelectedTimeFrame(timeFrame);
                        setIsPopoverOpen(false);
                      }}
                      data-chosen={isSelected || undefined}
                      className={cn("gap-1.5", isSelected && "font-medium")}
                    >
                      {/* Every row keeps the check's column, so names stay aligned whichever frame is selected. */}
                      <span className="flex size-4 shrink-0 items-center justify-center">
                        {isSelected ? <Check className="size-4 text-zinc-900" strokeWidth={3} /> : null}
                      </span>
                      <span>{timeFrame.name}</span>
                    </CommandItem>
                  );
                })}
              </CommandGroup>
            ))}
          </CommandList>
        </Command>
      </PopoverContent>
    </Popover>
  );
}
