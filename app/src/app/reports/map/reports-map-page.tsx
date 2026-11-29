"use client";

// Reports → Map (ppvxg2, owner 2026-11-28 21:07): the statistical variables of the units under a
// filter bar, shown two ways, as Search shows its units as a list and a map. Map draws the
// selection's regions sized by the variable, and a region clicked becomes the region filter; Top
// Units draws the largest or smallest units as bars. It is specialised: what draws well, one value
// per filter. Every choice lives in the address, so other pages link here with filters set, and
// "Statistical Units" hands the same units to Search for the full list.
import { useCallback, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { useAtomValue, useSetAtom } from "jotai";
import useSWR from "swr";
import type { Chart } from "highcharts";
import { chart } from "highcharts";
import { ArrowDown, ArrowUp, ChartBarBig, Map as MapIcon, Search, X } from "lucide-react";
import { useBaseData } from "@/atoms/base-data";
import { useTimeFrame } from "@/atoms/app-derived";
import { fetchSearchPageDataAtom, searchPageDataAtom, searchPageDataReadyAtom } from "@/atoms/search";
import { fetchWithAuthRefresh } from "@/context/RestClientStore";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { OptionsFilter } from "@/app/search/components/options-filter";
import { ACTIVE_FILTER_LOOK } from "@/app/search/components/table-toolbar";
import type { SearchFilterOption } from "@/app/search/search";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { ChartExportButton } from "@/components/chart-export-button";
import { buildChartExportFilenameBase } from "@/lib/chart-export";
import { UNIT_PATH, type MapUnitType } from "@/components/map/map-data";
import { getUnitTypeLabel, UnitTypeTabs } from "@/app/reports/unit-type-tabs";
import { valueOf, type Measure } from "@/app/reports/drilldown/measures";
import { MeasureTabs } from "@/app/reports/drilldown/measure-tabs";
import { MeasurePicker } from "./measure-picker";
import type { DrillDown, DrillDownPoint } from "@/app/reports/types/drill-down";
import { RegionMap } from "./region-map";
import { RegionUnitRows } from "./region-units";
import { readTopUnits, TOP_UNITS, topUnitsRestParams, type TopUnit } from "./read-top-units";
import {
  mapSearchHref,
  mapUrl,
  pickFilter,
  readMapUrl,
  regionFacetParams,
  type FilterKey,
  type MapState,
  type MapView,
} from "./map-url";

const ROW_HEIGHT = 32;
const BASE_HEIGHT = 50;

export default function ReportsMapPage() {
  const router = useRouter();
  const searchParams = useSearchParams();
  const urlState = useMemo(() => readMapUrl(new URLSearchParams(searchParams.toString())), [searchParams]);
  const { statDefinitions } = useBaseData();
  const { selectedTimeFrame } = useTimeFrame();
  const validOn = selectedTimeFrame?.valid_on ?? null;

  const unitsLabel = getUnitTypeLabel(urlState.unitType) ?? "Units";
  // The variables a unit has a size in (int and float); the map can also count the units.
  const variables = useMemo<Measure[]>(
    () =>
      statDefinitions
        .filter((d) => d.code && (d.type === "int" || d.type === "float"))
        .map((d) => ({ key: d.code!, label: d.name ?? d.code! })),
    [statDefinitions]
  );
  const measures = useMemo<Measure[]>(
    // The number of units reads "Count", as on the Drilldown: the unit type above names the units.
    () => (urlState.view === "map" ? [{ key: "count", label: "Count" }, ...variables] : variables),
    [urlState.view, variables]
  );
  // An address without a variable shows the number of units on the map, the first variable as
  // top units; a count asked of the top units falls to the first variable, as units have no count.
  const state: MapState = useMemo(() => {
    const known = measures.some((m) => m.key === urlState.variable);
    return { ...urlState, variable: known ? urlState.variable : (measures[0]?.key ?? null) };
  }, [urlState, measures]);
  const variable = measures.find((m) => m.key === state.variable) ?? null;

  // The state the next change builds on, so two changes in one moment do not undo each other.
  const latest = useRef(state);
  useGuardedEffect(
    () => {
      latest.current = state;
    },
    [state],
    "ReportsMap:latest"
  );
  // Every change is a step: Back returns to what was seen before.
  const go = useCallback(
    (patch: Partial<MapState>) => {
      const next = { ...latest.current, ...patch };
      latest.current = next;
      router.push(mapUrl(next), { scroll: false });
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
    "ReportsMap:fetchLookups"
  );

  const regionOptions = useMemo<SearchFilterOption[]>(
    () => lookups.allRegions.map((r) => ({ label: `${r.code ?? ""} ${r.name}`.trim(), value: r.path as string, humanReadableValue: `${r.code ?? ""} ${r.name}`.trim() })),
    [lookups.allRegions]
  );
  // An activity section (C, L) has no code of its own in the lookup; its path names it.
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

  // One picker per filter, Search's own popover; picking sets it, picking it again lifts it.
  const picker = (title: string, options: SearchFilterOption[], key: FilterKey) => (
    <OptionsFilter
      className="p-2"
      title={title}
      options={options}
      selectedValues={state[key] ? [state[key]] : []}
      onToggle={({ value }) => go(pickFilter(latest.current, key, value))}
      onReset={() => go({ [key]: null })}
    />
  );

  // The filters in force, read as one sentence: every one narrows the units (AND), and each can
  // be lifted on its own (owner 2026-11-28 16:38).
  const labelOf = (options: SearchFilterOption[], v: string) => options.find((o) => o.value === v)?.humanReadableValue ?? v;
  const chips: { key: string; label: string; clear: Partial<MapState> }[] = [
    ...(state.regionPath ? [{ key: "region", label: `Region ${labelOf(regionOptions, state.regionPath)}`, clear: { regionPath: null } }] : []),
    ...(state.activityPath ? [{ key: "activity", label: `Activity ${labelOf(activityOptions, state.activityPath)}`, clear: { activityPath: null } }] : []),
    ...(state.sectorPath ? [{ key: "sector", label: `Sector ${labelOf(sectorOptions, state.sectorPath)}`, clear: { sectorPath: null } }] : []),
    ...(state.legalFormCode ? [{ key: "legal", label: `Legal form ${labelOf(legalFormOptions, state.legalFormCode)}`, clear: { legalFormCode: null } }] : []),
    ...(state.statusCode ? [{ key: "status", label: `Status ${labelOf(statusOptions, state.statusCode)}`, clear: { statusCode: null } }] : []),
    ...(state.countryId ? [{ key: "country", label: `Country ${labelOf(countryOptions, state.countryId)}`, clear: { countryId: null } }] : []),
  ];

  const views: { view: MapView; label: string; Icon: typeof MapIcon }[] = [
    { view: "map", label: "Map", Icon: MapIcon },
    { view: "top", label: "Top Units", Icon: ChartBarBig },
  ];

  return (
    <div className="mx-auto flex w-full max-w-screen-2xl flex-col gap-4 px-2" data-reports-map="">
      {/* The two views of the same units, at the title's right as Search's view switch (owner
          2026-11-29 08:36); a toggle that marks the view shown, so it reads as where you are. */}
      <header className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 className="mb-3 text-2xl">Map: Statistical variables by region</h1>
          <p className="text-gray-600">
            Where the units are and which carry the totals, within the filters you choose. Search lists all of them.
          </p>
        </div>
        <div className="flex rounded-md border bg-white p-0.5" role="group" aria-label="Show the units as" data-reports-map-view="">
          {views.map(({ view, label, Icon }) => (
            <button
              key={view}
              type="button"
              aria-pressed={state.view === view}
              className={`flex items-center gap-1.5 rounded px-3 py-1.5 text-sm font-medium ${
                state.view === view ? "bg-gray-900 text-white" : "text-gray-600 hover:bg-gray-100"
              }`}
              onClick={() => go({ view })}
              data-reports-map-view-option={view}
            >
              <Icon className="h-4 w-4" />
              {label}
            </button>
          ))}
        </div>
      </header>
      {/* Two groups of choices, set apart quietly (owner 2026-11-29 09:01, no labels 09:05): what
          is counted (the unit type) and what it is measured by, a thin line between. */}
      <div className="flex flex-wrap items-center gap-x-4 gap-y-2">
        <div data-reports-map-group="unit-type">
          <UnitTypeTabs value={state.unitType} onValueChange={(unitType) => go({ unitType })} />
        </div>
        <div className="hidden h-9 w-px bg-gray-200 sm:block" aria-hidden />
        <div data-reports-map-group="measures">
        {/* The map's table holds several measures side by side, so the map picks one to draw and
            checks others to show beside it (MeasurePicker); the top units are bars of one. */}
        {state.view === "map" && measures.length > 0 && state.variable && (
          <MeasurePicker
            measures={measures}
            selected={[state.variable, ...state.shown]}
            primary={state.variable}
            onPrimary={(key) => go({ variable: key, shown: [] })}
            onSelected={(next) => go({ shown: next.filter((k) => k !== state.variable) })}
          />
        )}
        {state.view === "top" && measures.length > 0 && state.variable && (
          <MeasureTabs measures={measures} value={state.variable} onValueChange={(key) => go({ variable: key })} />
        )}
        </div>
      </div>
      <div className={`flex flex-wrap items-center gap-2 ${ACTIVE_FILTER_LOOK}`} data-reports-map-filters="">
        {picker("Region", regionOptions, "regionPath")}
        {picker("Activity", activityOptions, "activityPath")}
        {picker("Sector", sectorOptions, "sectorPath")}
        {picker("Legal form", legalFormOptions, "legalFormCode")}
        {picker("Status", statusOptions, "statusCode")}
        {picker("Country", countryOptions, "countryId")}
        {/* As Search's Clear filters (reset-filter-button.tsx): a quiet text button, shown only
            while a filter narrows the units. */}
        {chips.length > 0 && (
          <Button
            type="button"
            variant="ghost"
            size="sm"
            className="h-9 px-2 text-gray-600 hover:text-gray-900"
            onClick={() => go(Object.assign({}, ...chips.map((c) => c.clear)))}
            data-reports-map-clear-filters=""
          >
            <X className="h-4 w-4" />
            Clear filters
          </Button>
        )}
      </div>
      <div className="space-y-3 rounded bg-gray-50 p-4">
        {/* The filters say what the units are, in their own buttons (owner 2026-11-29 08:36), so
            no sentence of chips repeats them here. */}
        {state.view === "map" ? (
          <MapView state={state} measures={measures} validOn={validOn} frameName={selectedTimeFrame?.name ?? null} lookups={lookups} unitsLabel={unitsLabel} go={go} />
        ) : (
          <TopUnitsView state={state} variable={variable} unitsLabel={unitsLabel} validOn={validOn} chips={chips} go={go} />
        )}
        <div className="flex justify-end">
          {/* Outline, as Download chart: dark fill marks what is picked (owner 2026-11-29 09:01). */}
          <Button asChild variant="outline">
            <Link href={mapSearchHref(state)} data-reports-map-search="">
              <Search className="mr-1.5 h-4 w-4" />
              Statistical Units
            </Link>
          </Button>
        </div>
      </div>
    </div>
  );
}

/**
 * The selection's regions as circles, sized by the variable, under every filter: their figures
 * are statistical_unit_facet_drilldown's region branch (4mbvvw), the one canonical sum. Going
 * into a region sets the region filter, so the map is itself a way to filter.
 */
function MapView({
  state,
  measures,
  validOn,
  frameName,
  lookups,
  unitsLabel,
  go,
}: {
  readonly state: MapState;
  readonly measures: readonly Measure[];
  readonly validOn: string | null;
  readonly frameName: string | null;
  readonly lookups: { allLegalForms: { code: string | null; id: number | null }[]; allStatuses: { code: string; id: number }[] };
  readonly unitsLabel: string;
  readonly go: (patch: Partial<MapState>) => void;
}) {
  // The function takes the legal form and status by id.
  const ids = {
    legalFormId: state.legalFormCode ? (lookups.allLegalForms.find((l) => l.code === state.legalFormCode)?.id ?? null) : null,
    statusId: state.statusCode ? (lookups.allStatuses.find((s) => s.code === state.statusCode)?.id ?? null) : null,
  };
  const waitingForIds = (state.legalFormCode && ids.legalFormId == null) || (state.statusCode && ids.statusId == null);
  const params = validOn && !waitingForIds ? regionFacetParams(state, validOn, ids).toString() : null;
  const { data: answer, error, isLoading } = useSWR(
    params ? ["reports-map:regions", params] : null,
    async () => {
      const response = await fetchWithAuthRefresh(`/rest/rpc/statistical_unit_facet_drilldown?${params}`);
      if (!response.ok) throw new Error(`${response.status} ${(await response.text()).slice(0, 300)}`);
      return (await response.json()) as DrillDown & { stats: DrillDownPoint };
    },
    { revalidateOnFocus: false, keepPreviousData: true }
  );
  const shown = useMemo(() => {
    const byKey = new Map(measures.map((m) => [m.key, m]));
    const primary = byKey.get(state.variable ?? "") ?? measures[0];
    if (!primary) return [];
    const others = state.shown.filter((k) => k !== primary.key).flatMap((k) => byKey.get(k) ?? []);
    return [primary, ...others];
  }, [measures, state.variable, state.shown]);
  const region = useMemo(
    () => answer?.breadcrumb.region?.find((p) => p.path === state.regionPath) ?? (state.regionPath ? ({ path: state.regionPath, name: state.regionPath } as DrillDownPoint) : null),
    [answer, state.regionPath]
  );
  if (error) return <p className="text-sm text-red-700">{String((error as Error).message ?? error)}</p>;
  return (
    <RegionMap
      points={answer?.available.region}
      selection={answer?.stats}
      trail={answer?.breadcrumb.region}
      region={region}
      onSelect={(p) => go({ regionPath: p?.path ?? null })}
      measures={shown}
      unitType={state.unitType}
      frameName={frameName}
      isLoading={isLoading}
      order={state.order}
      onOrderChange={(order) => go({ order })}
      leaf={
        <RegionUnitRows
          state={state}
          measures={shown}
          firstVariable={measures.find((m) => m.key !== "count") ?? null}
          unitsLabel={unitsLabel}
          validOn={validOn}
          order={state.order}
          onOrderChange={(order) => go({ order })}
        />
      }
    />
  );
}

/** The largest or smallest units under the filters, as bars of the variable. */
function TopUnitsView({
  state,
  variable,
  unitsLabel,
  validOn,
  chips,
  go,
}: {
  readonly state: MapState;
  readonly variable: Measure | null;
  readonly unitsLabel: string;
  readonly validOn: string | null;
  readonly chips: { label: string }[];
  readonly go: (patch: Partial<MapState>) => void;
}) {
  const { statDefinitions, externalIdentTypes } = useBaseData();
  const { allDataSources } = useAtomValue(searchPageDataAtom);
  const params = useMemo(
    () =>
      validOn && variable
        ? topUnitsRestParams({ ...state, variable: variable.key }, validOn, { externalIdentTypes, statDefinitions, allDataSources }).toString()
        : null,
    [state, validOn, variable, externalIdentTypes, statDefinitions, allDataSources]
  );
  const { data: units, error, isLoading } = useSWR(
    params ? ["reports-map:top", params] : null,
    () => readTopUnits(new URLSearchParams(params!)),
    { revalidateOnFocus: false, keepPreviousData: true }
  );
  const [unitsChart, setUnitsChart] = useState<Chart | null>(null);
  const Arrow = state.order === "desc" ? ArrowDown : ArrowUp;
  // "The 15 largest", or as many as report the variable when fewer do (Frogn's M has 10).
  const shownCount = units && units.length < TOP_UNITS ? units.length : TOP_UNITS;
  const title = variable
    ? `The ${shownCount} ${state.order === "desc" ? "largest" : "smallest"} ${unitsLabel.toLowerCase()} by ${variable.label.toLowerCase()}`
    : "";
  if (!variable) return <p className="text-sm text-gray-500">No statistical variable adds up over units in this installation.</p>;
  return (
    <div className="space-y-3" data-reports-map-top="">
      <button
        type="button"
        className="flex items-center gap-1.5 rounded text-sm font-medium text-gray-900 hover:text-gray-600"
        title={state.order === "desc" ? "Show the smallest first" : "Show the largest first"}
        onClick={() => go({ order: state.order === "desc" ? "asc" : "desc" })}
        data-reports-map-order={state.order}
      >
        {title}
        <Arrow className="h-4 w-4" />
      </button>
      {error ? (
        <p className="text-sm text-red-700">{String((error as Error).message ?? error)}</p>
      ) : units && units.length > 0 ? (
        <UnitBars units={units} variable={variable} onChartReady={setUnitsChart} />
      ) : units && !isLoading ? (
        <p className="text-sm text-gray-500" data-reports-map-empty="">
          No {unitsLabel.toLowerCase()} here report {variable.label.toLowerCase()}.
        </p>
      ) : (
        <Skeleton className="h-[300px] w-full" />
      )}
      <ChartExportButton
        chart={unitsChart}
        title={title}
        subtitle={chips.map((c) => c.label).join(" and ") || "All units"}
        hasActiveFilter={chips.length > 0}
        filenameBase={buildChartExportFilenameBase("top_units", state.unitType, null)}
      />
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
  readonly variable: Measure;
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
    "ReportsMap:modules"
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
    "ReportsMap:createChart"
  );
  return <div ref={containerRef} data-reports-map-chart="" />;
}
