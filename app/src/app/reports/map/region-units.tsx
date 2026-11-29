"use client";

import Link from "next/link";
import useSWR from "swr";
import { ArrowDown, ArrowUp } from "lucide-react";
import { useAtomValue } from "jotai";
import { useBaseData } from "@/atoms/base-data";
import { searchPageDataAtom } from "@/atoms/search";
import { UNIT_PATH, type MapUnitType } from "@/components/map/map-data";
import { StatisticalUnitIcon } from "@/components/statistical-unit-icon";
import type { Measure } from "@/app/reports/drilldown/measures";
import { readTopUnits, TOP_UNITS, topUnitsRestParams } from "./read-top-units";
import type { MapState, TopOrder } from "./map-url";

const whole = (x: number) => Math.round(x).toLocaleString("en");

/**
 * What the unit rows order by and which columns they fill: the first shown variable, or
 * `firstVariable` when only the count is shown, as a single unit has no count. A variable the
 * table has no column for gets its own, so the order is always seen.
 */
export function regionUnitColumns(
  measures: readonly Measure[],
  firstVariable: Measure | null
): { by: Measure; columns: readonly Measure[] } | null {
  const by = measures.find((m) => m.key !== "count") ?? firstVariable;
  if (!by) return null;
  return { by, columns: measures.some((m) => m.key === by.key) ? measures : [...measures, by] };
}

/**
 * The largest units of a region with no regions below it, as rows of the map's own table (owner
 * 2026-11-29 09:36): at the lowest level the next step is the units, so they stand where the
 * subregions would, under the same columns, and the map stays in view. The rows are Top Units'
 * own (topUnitsRestParams, Search's first page), ordered by the primary measure, or by the first
 * variable while the circles show the count, as a single unit has no count; its Count cell stays
 * blank. Each name opens its unit.
 */
export function RegionUnitRows({
  state,
  measures,
  firstVariable,
  unitsLabel,
  validOn,
  order,
  onOrderChange,
}: {
  readonly state: MapState;
  /** The table's columns, the primary first. */
  readonly measures: readonly Measure[];
  /** The variable to order by when the primary is the count. */
  readonly firstVariable: Measure | null;
  readonly unitsLabel: string;
  readonly validOn: string | null;
  readonly order: TopOrder;
  readonly onOrderChange: (order: TopOrder) => void;
}) {
  const { statDefinitions, externalIdentTypes } = useBaseData();
  const { allDataSources } = useAtomValue(searchPageDataAtom);
  const chosen = regionUnitColumns(measures, firstVariable);
  const by = chosen?.by ?? null;
  const params =
    validOn && by
      ? topUnitsRestParams({ ...state, order, variable: by.key }, validOn, { externalIdentTypes, statDefinitions, allDataSources }).toString()
      : null;
  const { data: units, error, isLoading } = useSWR(params ? ["reports-map:region-units", params] : null, () => readTopUnits(new URLSearchParams(params!)), {
    revalidateOnFocus: false,
    keepPreviousData: true,
  });
  if (!chosen || !by) return null;
  const Arrow = order === "desc" ? ArrowDown : ArrowUp;
  // "The 15 largest", or as many as report the variable when fewer do.
  const shownCount = units && units.length < TOP_UNITS ? units.length : TOP_UNITS;
  const columns = chosen.columns;
  const span = columns.length + 2;
  return (
    <>
      <tr>
        <td colSpan={span} className="pt-3 pb-1">
          <button
            type="button"
            className="flex items-center gap-1.5 rounded text-sm font-medium text-gray-900 hover:text-gray-600"
            title={order === "desc" ? "Show the smallest first" : "Show the largest first"}
            onClick={() => onOrderChange(order === "desc" ? "asc" : "desc")}
            data-reports-map-region-units-order={order}
          >
            The {shownCount} {order === "desc" ? "largest" : "smallest"} {unitsLabel.toLowerCase()} by {by.label.toLowerCase()}
            <Arrow className="h-4 w-4" />
          </button>
        </td>
      </tr>
      {/* With only Count shown the units are ordered by a variable the table has no column for, so
          its own column is labelled here. */}
      {columns.length > measures.length && (
        <tr className="text-xs text-gray-500">
          <td />
          {columns.map((m) => (
            <td key={m.key} className={`pb-1 pl-3 text-right font-medium ${m.key === by.key ? "text-gray-900" : ""}`}>
              {m.key === "count" ? "" : m.label}
            </td>
          ))}
          <td />
        </tr>
      )}
      {error ? (
        <tr>
          <td colSpan={span} className="text-sm text-red-700">
            {String((error as Error).message ?? error)}
          </td>
        </tr>
      ) : units && units.length > 0 ? (
        units.map((u) => (
          <tr key={`${u.unit_type}-${u.unit_id}`} className="hover:bg-gray-50" data-reports-map-region-unit={u.unit_id}>
            <td className="py-1 pl-2">
              {/* The unit type's icon, as in Search's list (owner 2026-11-29 10:32): a row here opens a
                  unit rather than going into a region, and the icon says so before the click. The
                  name is cut at 10rem, so three columns of figures stay within the panel at its narrowest
                  (440 px inside, Kongsvinger 2026-11-29); the full
                  name is in the title. */}
              <Link
                href={`/${UNIT_PATH[u.unit_type as MapUnitType]}/${u.unit_id}/statistical-variables`}
                className="inline-flex max-w-[10rem] items-center gap-1.5 underline-offset-2 hover:underline"
                title={`Open ${u.name}`}
              >
                <StatisticalUnitIcon type={u.unit_type as MapUnitType} className="h-4 w-4 shrink-0" />
                <span className="truncate">{u.name}</span>
              </Link>
            </td>
            {columns.map((m) => {
              const sum = m.key === "count" ? null : (u.stats_summary?.[m.key] as { sum?: number } | undefined)?.sum;
              return (
                <td key={m.key} className={`py-1 pl-3 text-right tabular-nums ${m.key === by.key ? "font-medium" : ""}`}>
                  {m.key === "count" ? "" : sum != null ? whole(Number(sum)) : <span className="text-gray-400">–</span>}
                </td>
              );
            })}
            <td />
          </tr>
        ))
      ) : (
        <tr>
          <td colSpan={span} className="py-1 pl-2 text-sm text-gray-500" data-reports-map-region-units-empty="">
            {units && !isLoading ? `No ${unitsLabel.toLowerCase()} here report ${by.label.toLowerCase()}.` : "…"}
          </td>
        </tr>
      )}
    </>
  );
}
