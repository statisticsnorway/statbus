"use client";

import { useState } from "react";
import type { Map as MapLibreMap } from "maplibre-gl";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";

const NODE_RADIUS = 10;
const compact = new Intl.NumberFormat("en", { notation: "compact", maximumFractionDigits: 1 });

/** A figure's pill: wide enough for its digits at the 10 px bold font, never narrower than round. */
function pillWidth(text: string): number {
  return Math.max(2 * NODE_RADIUS, 8 + text.length * 6.2);
}

/** One leg of every circle: what its pill counts, in which colour, named for its tooltip. */
export interface SpiderLeg {
  key: string;
  colour: string;
  /** How the tooltip names the figure after the number, e.g. "enterprise" or "employees". */
  name: string;
}

/** A circle the legs start from, with the figure of each leg. */
export interface SpiderPoint {
  path: string;
  name: string;
  /** What sizes the circle; the larger ones keep their pills when columns would overlap. */
  total: number;
  coordinates: [number, number];
  values: Record<string, number>;
}

/**
 * Several figures of each region, drawn as legs from its circle (owner 2026-11-24, z2qt08): one
 * short leg per figure to a pill in that figure's colour with its value, the pills in a column to
 * the circle's right. Search's map draws a leg per picked unit type (region-spiders under
 * app/search/map), Reports → Map a leg per shown measure (owner 2026-11-29 09:34), so both read
 * the same way. Every circle in view can have its pills (owner 2026-11-24: Trøndelag's 38
 * municipalities showed none under a cap of 25); pills that would overlap other pills are left
 * out, the focused and the largest regions first, as the map leaves out labels that collide. A
 * click on a pill picks that region, as a click on its circle does.
 */
export function SpiderLegs({
  map,
  points,
  legs,
  focus,
  radius,
  onPick,
}: {
  map: MapLibreMap;
  points: readonly SpiderPoint[];
  legs: readonly SpiderLeg[];
  /** The region whose preview is open: it keeps its legs when the others are left out. */
  focus: string | null;
  /** A circle's radius in px as the map draws it, given the largest total in view. */
  radius: (total: number, topInView: number) => number;
  onPick: (point: SpiderPoint) => void;
}) {
  // The map's view, read again on every move so the legs follow their circles.
  const [, setTick] = useState(0);
  useGuardedEffect(
    () => {
      const redraw = () => setTick((t) => t + 1);
      map.on("move", redraw);
      map.on("resize", redraw);
      return () => {
        map.off("move", redraw);
        map.off("resize", redraw);
      };
    },
    [map],
    "SpiderLegs:follow"
  );

  if (legs.length < 2) return null;
  const bounds = map.getBounds();
  const inView = points.filter((f) => bounds.contains(f.coordinates));
  const top = inView.reduce((m, f) => Math.max(m, f.total), 1);
  const gap = 2 * NODE_RADIUS + 3;
  // Every circle in view, with its label below it (as the label layer places it by default).
  const circleBoxes = inView.map((f) => {
    const p = map.project(f.coordinates);
    const r = radius(f.total, top);
    const labelHalf = Math.max(30, f.name.length * 3.8);
    return { path: f.path, total: f.total, box: [Math.min(p.x - r, p.x - labelHalf), p.y - r, Math.max(p.x + r, p.x + labelHalf), p.y + r + 34] as [number, number, number, number] };
  });
  const overlaps = (a: [number, number, number, number], b: [number, number, number, number]) => a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3];
  // Which regions show their pills, by one rule (owner 2026-11-24: Trondheim showed none while
  // Malvik beside it did): the focused region first, then by size, largest first. A region's
  // column is left out when it would cover a column already placed or the circle or label of a
  // larger region; a smaller neighbour gives way to it rather than the other way round. Left-out
  // figures are in the list beside the map.
  const placed: { f: SpiderPoint; x: number; y: number; r: number; box: [number, number, number, number] }[] = [];
  const order = [...inView].sort((a, b) => Number(b.path === focus) - Number(a.path === focus) || b.total - a.total);
  const placedPaths = new Set<string>();
  for (const f of order) {
    const p = map.project(f.coordinates);
    const r = radius(f.total, top);
    const width = 14 + Math.max(...legs.map((l) => pillWidth(compact.format(f.values[l.key] ?? 0))));
    const half = (legs.length * gap) / 2;
    // The column stands to the circle's upper right, its last pill level with the circle's
    // centre, so it clears the region's own name and figure below the circle.
    const box: [number, number, number, number] = [p.x + r, p.y - 2 * half + gap / 2, p.x + r + width, p.y + gap / 2];
    const isFocus = f.path === focus;
    const coversColumn = placed.some((o) => overlaps(box, o.box));
    // A larger region's circle and label, and those of regions already showing pills, stay clear.
    const coversLarger = circleBoxes.some((c) => c.path !== f.path && (c.total > f.total || placedPaths.has(c.path)) && overlaps(box, c.box));
    if (isFocus || (!coversColumn && !coversLarger)) {
      placed.push({ f, x: p.x, y: p.y, r, box });
      placedPaths.add(f.path);
    }
  }
  // A smaller region whose circle or label a placed column covers loses its own column, so a
  // number never sits on top of another region.
  const shownColumns = placed.filter(
    (s) => !placed.some((o) => o !== s && o.f.total > s.f.total && overlaps(o.box, circleBoxes.find((c) => c.path === s.f.path)!.box))
  );

  return (
    <svg className="pointer-events-none absolute inset-0 h-full w-full overflow-hidden" aria-hidden={shownColumns.length === 0} data-region-spiders="">
      {shownColumns.map(({ f, x, y: cy, r }) => {
        // The pills stand in a column to the circle's right, each led to by a short leg from the
        // circle's rim.
        const left = x + r + 14;
        return (
          <g key={f.path} data-region-spider={f.path}>
            {legs.map((leg, i) => {
              const y = cy - (legs.length - 1 - i) * gap;
              const value = f.values[leg.key] ?? 0;
              const text = compact.format(value);
              const w = pillWidth(text);
              const label = `${f.name}: ${value.toLocaleString("en")} ${leg.name}`;
              const a = Math.atan2(y - cy, left - x);
              return (
                <g key={leg.key} className="pointer-events-auto cursor-pointer" onClick={() => onPick(f)} role="button" aria-label={label} data-region-spider-node={leg.key}>
                  <title>{label}</title>
                  <line x1={x + r * Math.cos(a)} y1={cy + r * Math.sin(a)} x2={left} y2={y} stroke="#4b5563" strokeWidth={1.5} />
                  <rect x={left} y={y - NODE_RADIUS} width={w} height={2 * NODE_RADIUS} rx={NODE_RADIUS} fill={leg.colour} stroke="#ffffff" strokeWidth={2} />
                  <text x={left + w / 2} y={y} textAnchor="middle" dominantBaseline="central" fontSize={10} fontWeight={600} fill="#ffffff">
                    {text}
                  </text>
                </g>
              );
            })}
          </g>
        );
      })}
    </svg>
  );
}
