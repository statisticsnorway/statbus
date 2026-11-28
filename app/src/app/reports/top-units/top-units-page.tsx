"use client";

// Reports → Top Units (ppvxg2, owner 2026-11-28 16:38): the units of one type, narrowed by a
// subset of Search's filters, graphed as bars by one statistical variable: who carries a total.
// The Drilldown links here with its region, activity and unit type; every filter can be widened
// or changed here, and "Statistical Units" hands the same units to Search's full list.
import { useCallback, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { useAtomValue, useSetAtom } from "jotai";
import useSWR from "swr";
import type { Chart } from "highcharts";
import { chart } from "highcharts";
import { ArrowDown, ArrowUp, Search, X } from "lucide-react";
import { useBaseData } from "@/atoms/base-data";
import { useTimeFrame } from "@/atoms/app-derived";
import { fetchSearchPageDataAtom, searchPageDataAtom, searchPageDataReadyAtom } from "@/atoms/search";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { OptionsFilter } from "@/app/search/components/options-filter";
import type { SearchFilterOption } from "@/app/search/search";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { ChartExportButton } from "@/components/chart-export-button";
import { buildChartExportFilenameBase } from "@/lib/chart-export";
import { UNIT_PATH, type MapUnitType } from "@/components/map/map-data";
import { getUnitTypeLabel, UnitTypeTabs } from "@/app/reports/unit-type-tabs";
import { valueOf } from "@/app/reports/drilldown/measures";
import { readTopUnits, TOP_UNITS, type TopUnit } from "./read-top-units";
import {
  pickFilter,
  readTopUnitsUrl,
  topUnitsRestFilters,
  topUnitsSearchHref,
  topUnitsUrl,
  type ListKey,
  type TopUnitsState,
  type TreeKey,
} from "./top-units-url";

const ROW_HEIGHT = 32;
const BASE_HEIGHT = 50;

export default function TopUnitsPage() {
  const router = useRouter();
  const searchParams = useSearchParams();
  const urlState = useMemo(() => readTopUnitsUrl(new URLSearchParams(searchParams.toString())), [searchParams]);
  const { statDefinitions } = useBaseData();
  const { selectedTimeFrame } = useTimeFrame();
  const validOn = selectedTimeFrame?.valid_on ?? null;

  // The variables a unit has a size in: those that add up over units (int and float).
  const variables = useMemo(
    () =>
      statDefinitions
        .filter((d) => d.code && (d.type === "int" || d.type === "float"))
        .map((d) => ({ key: d.code!, label: d.name ?? d.code! })),
    [statDefinitions]
  );
  // An address without a variable (a Drilldown showing the number of units) graphs the first.
  const state: TopUnitsState = useMemo(
    () => ({ ...urlState, variable: urlState.variable ?? variables[0]?.key ?? null }),
    [urlState, variables]
  );
  const variable = variables.find((v) => v.key === state.variable) ?? null;
  const unitsLabel = getUnitTypeLabel(state.unitType) ?? "Units";

  // The state the next change builds on, so two changes in one moment do not undo each other.
  const latest = useRef(state);
  useGuardedEffect(
    () => {
      latest.current = state;
    },
    [state],
    "TopUnits:latest"
  );
  // Every change is a step: Back returns to the units seen before.
  const go = useCallback(
    (patch: Partial<TopUnitsState>) => {
      const next = { ...latest.current, ...patch };
      latest.current = next;
      router.push(topUnitsUrl(next), { scroll: false });
    },
    [router]
  );

  // The filters' choices: Search's own lookup lists, read once and shared with Search.
  const lookups = useAtomValue(searchPageDataAtom);
  const lookupsReady = useAtomValue(searchPageDataReadyAtom);
  const fetchLookups = useSetAtom(fetchSearchPageDataAtom);
  useGuardedEffect(
    () => {
      if (!lookupsReady) void fetchLookups();
    },
    [lookupsReady, fetchLookups],
    "TopUnits:fetchLookups"
  );

  const filters = useMemo(() => topUnitsRestFilters(state), [state]);
  const { data: units, error, isLoading } = useSWR(
    validOn && state.variable ? ["top-units", JSON.stringify(filters), validOn, state.variable, state.order] : null,
    () => readTopUnits(filters, validOn!, state.variable!, state.order),
    { revalidateOnFocus: false, keepPreviousData: true }
  );
  const [unitsChart, setUnitsChart] = useState<Chart | null>(null);

  const regionOptions = useMemo<SearchFilterOption[]>(
    () => lookups.allRegions.map((r) => ({ label: `${r.code ?? ""} ${r.name}`.trim(), value: r.path as string, humanReadableValue: `${r.code ?? ""} ${r.name}`.trim() })),
    [lookups.allRegions]
  );
  // An activity section (C, L) has no code of its own in the lookup; its path names it, as the
  // Drilldown shows "L - Omsetning og drift av fast eiendom".
  const activityOptions = useMemo<SearchFilterOption[]>(
    () =>
      lookups.allActivityCategories.map((a) => {
        const label = `${a.code || a.path} ${a.name}`;
        return { label, value: a.path as string, humanReadableValue: label };
      }),
    [lookups.allActivityCategories]
  );
  const sectorOptions = useMemo<SearchFilterOption[]>(
    () => lookups.allSectors.map((s) => ({ label: `${s.code ?? ""} ${s.name}`.trim(), value: s.path as string, humanReadableValue: `${s.code ?? ""} ${s.name}`.trim() })),
    [lookups.allSectors]
  );
  const legalFormOptions = useMemo<SearchFilterOption[]>(
    () => lookups.allLegalForms.map((l) => ({ label: `${l.code} ${l.name}`, value: l.code, humanReadableValue: `${l.code} ${l.name}` })),
    [lookups.allLegalForms]
  );
  const statusOptions = useMemo<SearchFilterOption[]>(
    () => lookups.allStatuses.map((s) => ({ label: s.name!, value: s.code!, humanReadableValue: s.name! })),
    [lookups.allStatuses]
  );
  const countryOptions = useMemo<SearchFilterOption[]>(
    () => lookups.allCountries.filter((c) => c.id != null).map((c) => ({ label: `${c.name} (${c.iso_2})`, value: String(c.id), humanReadableValue: c.name ?? String(c.id) })),
    [lookups.allCountries]
  );

  // One picker per filter, Search's own popover; picking writes the address (pickFilter).
  const single = (title: string, options: SearchFilterOption[], value: string | null, key: TreeKey) => (
    <OptionsFilter
      className="h-9 p-2"
      title={title}
      options={options}
      selectedValues={value ? [value] : []}
      onToggle={({ value: v }) => go(pickFilter(latest.current, key, v))}
      onReset={() => go({ [key]: null })}
    />
  );
  const multi = (title: string, options: SearchFilterOption[], values: string[], key: ListKey) => (
    <OptionsFilter
      className="h-9 p-2"
      title={title}
      options={options}
      selectedValues={values}
      onToggle={({ value: v }) => go(pickFilter(latest.current, key, v))}
      onReset={() => go({ [key]: [] })}
    />
  );

  // The filters in force, read as one sentence: every one narrows the units (AND), and each can
  // be lifted on its own (owner 2026-11-28 16:38: two separate "Only units in" lines read as two
  // alternatives).
  const labelOf = (options: SearchFilterOption[], v: string) => options.find((o) => o.value === v)?.humanReadableValue ?? v;
  const chips: { key: string; label: string; clear: Partial<TopUnitsState> }[] = [
    ...(state.regionPath ? [{ key: "region", label: `Region ${labelOf(regionOptions, state.regionPath)}`, clear: { regionPath: null } }] : []),
    ...(state.activityPath ? [{ key: "activity", label: `Activity ${labelOf(activityOptions, state.activityPath)}`, clear: { activityPath: null } }] : []),
    ...(state.sectorPath ? [{ key: "sector", label: `Sector ${labelOf(sectorOptions, state.sectorPath)}`, clear: { sectorPath: null } }] : []),
    ...(state.legalFormCodes.length ? [{ key: "legal", label: `Legal form ${state.legalFormCodes.map((c) => labelOf(legalFormOptions, c)).join(" or ")}`, clear: { legalFormCodes: [] } }] : []),
    ...(state.statusCodes.length ? [{ key: "status", label: `Status ${state.statusCodes.map((c) => labelOf(statusOptions, c)).join(" or ")}`, clear: { statusCodes: [] } }] : []),
    ...(state.countryIds.length ? [{ key: "country", label: `Country ${state.countryIds.map((c) => labelOf(countryOptions, c)).join(" or ")}`, clear: { countryIds: [] } }] : []),
  ];

  const Arrow = state.order === "desc" ? ArrowDown : ArrowUp;
  const title = variable
    ? `The ${TOP_UNITS} ${state.order === "desc" ? "largest" : "smallest"} ${unitsLabel.toLowerCase()} by ${variable.label.toLowerCase()}`
    : "";

  return (
    <div className="mx-auto flex w-full max-w-5xl flex-col gap-4 px-2" data-top-units="">
      <header className="text-center">
        <h1 className="mb-3 text-2xl">Top Units</h1>
        <p className="text-gray-600">The largest or smallest units by a statistical variable, within the filters you choose</p>
      </header>
      <UnitTypeTabs value={state.unitType} onValueChange={(unitType) => go({ unitType })} />
      {variables.length > 0 && (
        <div className="flex flex-wrap gap-1.5" role="group" aria-label="Variable" data-top-units-variables="">
          {variables.map((v) => (
            <button
              key={v.key}
              type="button"
              aria-pressed={v.key === state.variable}
              className={`rounded-lg border px-2.5 py-1 text-sm font-medium ${
                v.key === state.variable ? "border-gray-900 bg-gray-900 text-white" : "border-gray-200 bg-white text-gray-600 hover:bg-gray-50"
              }`}
              onClick={() => go({ variable: v.key })}
              data-top-units-variable={v.key}
            >
              {v.label}
            </button>
          ))}
        </div>
      )}
      <div className="flex flex-wrap items-center gap-2" data-top-units-filters="">
        {single("Region", regionOptions, state.regionPath, "regionPath")}
        {single("Activity", activityOptions, state.activityPath, "activityPath")}
        {single("Sector", sectorOptions, state.sectorPath, "sectorPath")}
        {multi("Legal form", legalFormOptions, state.legalFormCodes, "legalFormCodes")}
        {multi("Status", statusOptions, state.statusCodes, "statusCodes")}
        {multi("Country", countryOptions, state.countryIds, "countryIds")}
      </div>
      <div className="space-y-3 rounded bg-gray-50 p-4">
        <p className="flex flex-wrap items-center gap-1.5 text-sm" data-top-units-scope="">
          <span className="text-gray-500">{unitsLabel}</span>
          {chips.length === 0 && <span className="text-gray-500">everywhere</span>}
          {chips.map((c, i) => (
            <span key={c.key} className="flex items-center gap-1.5">
              <span className="text-gray-400">{i === 0 ? "in" : "and"}</span>
              <span className="flex items-center gap-1 rounded border border-gray-300 bg-white py-0.5 pl-1.5 pr-0.5 font-medium" data-top-units-chip={c.key}>
                {c.label}
                <button
                  type="button"
                  className="rounded p-0.5 text-gray-500 hover:bg-gray-200 hover:text-gray-900"
                  title={`Lift ${c.label}`}
                  aria-label={`Lift ${c.label}`}
                  onClick={() => go(c.clear)}
                >
                  <X className="h-3.5 w-3.5" />
                </button>
              </span>
            </span>
          ))}
        </p>
        {variable && (
          <button
            type="button"
            className="flex items-center gap-1.5 rounded text-sm font-medium text-gray-900 hover:text-gray-600"
            title={state.order === "desc" ? "Show the smallest first" : "Show the largest first"}
            onClick={() => go({ order: state.order === "desc" ? "asc" : "desc" })}
            data-top-units-order={state.order}
          >
            {title}
            <Arrow className="h-4 w-4" />
          </button>
        )}
        {error ? (
          <p className="text-sm text-red-700">{String((error as Error).message ?? error)}</p>
        ) : !variable ? (
          <p className="text-sm text-gray-500">No statistical variable adds up over units in this installation.</p>
        ) : units && units.length > 0 ? (
          <UnitBars units={units} variable={variable} onChartReady={setUnitsChart} />
        ) : units && !isLoading ? (
          <p className="text-sm text-gray-500" data-top-units-empty="">
            No {unitsLabel.toLowerCase()} here report {variable.label.toLowerCase()}.
          </p>
        ) : (
          <Skeleton className="h-[300px] w-full" />
        )}
        <div className="flex items-center justify-between gap-2">
          <ChartExportButton
            chart={unitsChart}
            title={title}
            subtitle={chips.map((c) => c.label).join(" and ") || "All units"}
            hasActiveFilter={chips.length > 0}
            filenameBase={buildChartExportFilenameBase("top_units", state.unitType, null)}
          />
          <Button asChild>
            <Link href={topUnitsSearchHref(state)} data-top-units-search="">
              <Search className="mr-1.5 h-4 w-4" />
              Statistical Units
            </Link>
          </Button>
        </div>
      </div>
    </div>
  );
}

/** The units as bars of the variable; a bar opens the unit's own statistical variables. */
function UnitBars({
  units,
  variable,
  onChartReady,
}: {
  readonly units: readonly TopUnit[];
  readonly variable: { key: string; label: string };
  readonly onChartReady: (chart: Chart | null) => void;
}) {
  const containerRef = useRef<HTMLDivElement>(null);
  const router = useRouter();
  // Highcharts' accessibility and export modules, as the Drilldown loads them, before the chart is
  // drawn: the export module gives Download chart its PNG, CSV and XLSX.
  const [modulesLoaded, setModulesLoaded] = useState(false);
  useGuardedEffect(
    () => {
      void Promise.all([
        import("highcharts/modules/accessibility"),
        import("highcharts/modules/exporting").then(() => import("highcharts/modules/export-data")),
      ]).then(() => setModulesLoaded(true));
    },
    [],
    "TopUnits:modules"
  );
  useGuardedEffect(
    () => {
      if (!containerRef.current || !modulesLoaded) return;
      const instance = chart({
        lang: { thousandsSep: " ", exportData: { categoryHeader: "Unit" } },
        chart: {
          type: "bar",
          height: BASE_HEIGHT + ROW_HEIGHT * units.length,
          renderTo: containerRef.current,
          backgroundColor: "transparent",
        },
        exporting: { buttons: { contextButton: { enabled: false } } },
        title: { text: "" },
        credits: { href: "", style: { cursor: "default" } },
        xAxis: { type: "category", labels: { style: { color: "#111827" } } },
        yAxis: { title: { text: variable.label }, labels: { enabled: false }, gridLineColor: "transparent" },
        tooltip: { headerFormat: "", pointFormat: "{point.name}: <b>\u200e{point.y}</b>", outside: true, useHTML: true },
        plotOptions: {
          series: {
            borderWidth: 0,
            cursor: "pointer",
            dataLabels: { enabled: true, format: "{point.y:,.0f}", style: { fontWeight: "normal", textOutline: "none" } },
            point: {
              events: {
                click: function () {
                  const u = this.options.custom as TopUnit | undefined;
                  if (u) router.push(`/${UNIT_PATH[u.unit_type as MapUnitType]}/${u.unit_id}/statistical-variables`);
                },
              },
            },
          },
        },
        series: [
          {
            type: "bar",
            name: variable.label,
            showInLegend: false,
            groupPadding: 0.05,
            minPointLength: 3,
            color: "#86ABD4",
            data: units.map((u) => ({
              name: u.name,
              y: valueOf({ count: 1, stats_summary: (u.stats_summary ?? {}) as never }, variable.key),
              custom: u,
            })),
          },
        ],
      });
      onChartReady(instance);
      return () => {
        onChartReady(null);
        instance.destroy();
      };
    },
    [units, variable, onChartReady, router, modulesLoaded],
    "TopUnits:createChart"
  );
  return <div ref={containerRef} data-top-units-chart="" />;
}
