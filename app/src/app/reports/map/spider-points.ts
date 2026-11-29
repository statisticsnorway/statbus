import type { SpiderPoint } from "@/components/map/spider-legs";
import { valueOf, type Figures, type Measure } from "@/app/reports/drilldown/measures";

/** A region's circle as RegionMap places it: its path and name, at its centre. */
export interface PlacedRegion {
  path: string;
  name: string;
  coordinates: [number, number];
}

/**
 * The spider's points on Reports → Map (owner 2026-11-29 09:34): one per circle, with the figure
 * of each shown measure, read with valueOf as the table's cells are, so a pill and its row always
 * say the same. A circle's total is the primary's figure, which sizes it. At the lowest level the
 * one circle is the selection itself, so it carries the selection's own figures (owner 2026-11-29
 * 10:31, Kongsvinger); a part not yet read has no point.
 */
export function spiderPoints({
  placed,
  parts,
  selection,
  isLeaf,
  measures,
}: {
  placed: readonly PlacedRegion[];
  parts: readonly (Figures & { path: string })[];
  selection: Figures | null | undefined;
  isLeaf: boolean;
  /** The shown measures, the primary first. */
  measures: readonly Measure[];
}): SpiderPoint[] {
  const primary = measures[0];
  if (!primary) return [];
  return placed.flatMap((r) => {
    const figures = isLeaf ? selection : parts.find((p) => p.path === r.path);
    if (!figures) return [];
    return [
      {
        path: r.path,
        name: r.name,
        total: isLeaf ? 1 : valueOf(figures, primary.key),
        coordinates: r.coordinates,
        values: Object.fromEntries(measures.map((m) => [m.key, valueOf(figures, m.key)])),
      },
    ];
  });
}
