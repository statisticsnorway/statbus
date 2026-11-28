"use client";

import Link from "next/link";
import useSWR from "swr";
import { ArrowDown, ArrowUp, SquareArrowOutUpRight } from "lucide-react";
import { UNIT_PATH, type MapUnitType } from "@/components/map/map-data";
import { MapPanelSkeleton } from "@/components/map/map-panel-states";
import { readRegionUnits, type UnitOrder } from "./region-units";
import { valueOf, type Figures, type Measure } from "./measures";

const whole = (x: number) => Math.round(x).toLocaleString("en");

/**
 * The units that make up a lowest-level region's total for the primary variable, as rows of a
 * table whose columns are the shown measures (owner 2026-11-28 14:55: at the lowest level the
 * question is which units contribute, so the list is ordered by the variable and the arrow
 * flips largest or smallest first). For the number of units there is no ordering by size, so the
 * list is left to Search, where all of them are.
 */
export function TopUnitRows({
  unitType,
  unitsLabel,
  regionPath,
  activityPath,
  validOn,
  measures,
  order,
  onOrder,
}: {
  readonly unitType: UnitType;
  readonly unitsLabel: string;
  readonly regionPath: string;
  readonly activityPath: string | null;
  readonly validOn: string | null;
  readonly measures: readonly Measure[];
  readonly order: UnitOrder;
  readonly onOrder: (order: UnitOrder) => void;
}) {
  const primary = measures[0];
  const byVariable = primary.key !== "count";
  const { data: units } = useSWR(
    validOn && byVariable ? ["drilldown:units", unitType, regionPath, activityPath ?? "", validOn, primary.key, order] : null,
    () => readRegionUnits(unitType, regionPath, activityPath, validOn!, primary.key, order),
    { revalidateOnFocus: false, keepPreviousData: true }
  );
  if (!byVariable) return null;
  const Arrow = order === "desc" ? ArrowDown : ArrowUp;
  return (
    <>
      <tr>
        <td colSpan={measures.length + 2} className="pt-3" data-drilldown-units="">
          <button
            type="button"
            className="flex items-center gap-1 rounded text-xs font-medium uppercase tracking-wide text-gray-500 hover:text-gray-900"
            title={order === "desc" ? "Show the smallest first" : "Show the largest first"}
            onClick={() => onOrder(order === "desc" ? "asc" : "desc")}
            data-drilldown-units-order={order}
          >
            {order === "desc" ? "Largest" : "Smallest"} {unitsLabel.toLowerCase()} by {primary.label.toLowerCase()}
            <Arrow className="h-3.5 w-3.5" />
          </button>
        </td>
      </tr>
      {!units && (
        <tr>
          <td colSpan={measures.length + 2}>
            <MapPanelSkeleton rows={8} />
          </td>
        </tr>
      )}
      {(units ?? []).map((u) => {
        const figures: Figures = { count: 1, stats_summary: (u.stats_summary ?? {}) as Figures["stats_summary"] };
        return (
          <tr key={`${u.unit_type}:${u.unit_id}`} data-drilldown-unit={`${u.unit_type}:${u.unit_id}`}>
            <td className="max-w-[16rem] truncate py-0.5 pl-2" title={u.name}>
              {u.name}
            </td>
            {measures.map((m) => (
              <td key={m.key} className={`py-0.5 pl-3 text-right tabular-nums ${m.key === primary.key ? "font-medium" : ""}`}>
                {whole(valueOf(figures, m.key))}
              </td>
            ))}
            {/* Opens the unit's own statistical variables, the page that matches what this view
                shows. It leaves the Drilldown, so the box-out icon. */}
            <td className="pr-1 text-right">
              <span className="flex justify-end">
                <Link
                  href={`/${UNIT_PATH[u.unit_type as MapUnitType]}/${u.unit_id}/statistical-variables`}
                  className="rounded p-1 text-gray-400 hover:bg-gray-200 hover:text-gray-900"
                  title={`Open ${u.name}'s statistical variables`}
                  aria-label={`Open ${u.name}'s statistical variables`}
                  data-drilldown-unit-link={`${u.unit_type}:${u.unit_id}`}
                >
                  <SquareArrowOutUpRight className="h-4 w-4" />
                </Link>
              </span>
            </td>
          </tr>
        );
      })}
    </>
  );
}

/**
 * The contributors as a table of their own, for the bars view: the measures as headings, then
 * the same rows as the map view's table shows below its selection.
 */
export function TopUnitsTable(props: Parameters<typeof TopUnitRows>[0]) {
  if (props.measures[0].key === "count") return null;
  return (
    <table className="w-full max-w-3xl border-collapse text-sm" data-drilldown-units-table="">
      <thead>
        <tr className="text-xs text-gray-500">
          <th />
          {props.measures.map((m, i) => (
            <th key={m.key} className={`pb-1 pl-3 text-right font-medium ${i === 0 ? "text-gray-900" : ""}`}>
              {m.label}
            </th>
          ))}
          <th className="w-10" />
        </tr>
      </thead>
      <tbody>
        <TopUnitRows {...props} />
      </tbody>
    </table>
  );
}
