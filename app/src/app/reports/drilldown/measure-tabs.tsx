"use client";

import { Tabs, TabsList, TabsTrigger } from "@/components/ui/tabs";
import type { Measure } from "./measures";

/**
 * The one measure a report draws, as the Drilldown always chose it (owner 2026-11-28 22:38):
 * rounded tabs, the chosen one dark. "count" reads "Count", since the unit type beside it already
 * names the units.
 */
export function MeasureTabs({
  measures,
  value,
  onValueChange,
}: {
  readonly measures: readonly Measure[];
  readonly value: string;
  readonly onValueChange: (key: string) => void;
}) {
  return (
    <Tabs value={value} onValueChange={onValueChange}>
      <TabsList className="flex w-fit gap-1 rounded-full" aria-label="Measure" data-measure-tabs="">
        {measures.map((m) => (
          <TabsTrigger
            key={m.key}
            value={m.key}
            className="rounded-full hover:text-zinc-800 data-[state=active]:bg-zinc-800 data-[state=active]:text-zinc-50 data-[state=active]:shadow-sm"
            data-measure={m.key}
          >
            {m.key === "count" ? "Count" : m.label}
          </TabsTrigger>
        ))}
      </TabsList>
    </Tabs>
  );
}
