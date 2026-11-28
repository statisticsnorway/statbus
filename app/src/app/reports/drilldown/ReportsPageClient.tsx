"use client";

import { useDrillDownData } from "@/app/reports/drilldown/use-drill-down-data";
import { useMemo, useState } from "react";
import type { Chart } from "highcharts";
import { Map as MapIcon } from "lucide-react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { BreadCrumb } from "@/app/reports/drilldown/bread-crumb";
import { DrillDownChart } from "@/app/reports/drilldown/drill-down-chart";
import { SearchLink } from "@/app/reports/drilldown/search-link";
import { MeasurePicker } from "@/app/reports/drilldown/measure-picker";
import { mapHref } from "@/app/reports/map/map-url";
import { valueOf, type Measure } from "@/app/reports/drilldown/measures";
import { useBaseData } from "@/atoms/base-data";
import { useTimeFrame } from "@/atoms/app-derived";
import { Skeleton } from "@/components/ui/skeleton";
import { getUnitTypeLabel, UnitTypeTabs } from "@/app/reports/unit-type-tabs";
import { ChartExportButton } from "@/components/chart-export-button";
import {
  buildChartExportFilenameBase,
  joinSubtitleParts,
} from "@/lib/chart-export";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import type { DrillDownPoint } from "@/app/reports/types/drill-down";
import { WithinNote } from "@/app/reports/drilldown/within-note";
import { unitOrderParam } from "@/app/reports/drilldown/region-units";
import Link from "next/link";
import { Button } from "@/components/ui/button";

export default function ReportsPageClient({}) {
  const [highchartsModulesLoaded, setHighchartsModulesLoaded] = useState(false);
  const [maxStatValuesNoFiltering, setMaxStatValuesNoFiltering] = useState<
    Record<string, { region: number; activity: number }>
  >({});
  const [regionChart, setRegionChart] = useState<Chart | null>(null);
  const [activityChart, setActivityChart] = useState<Chart | null>(null);
  const [scaleRegionToSelection, setScaleRegionToSelection] = useState(false);
  const [scaleActivityToSelection, setScaleActivityToSelection] =
    useState(false);
  const {
    drillDown,
    isLoading,
    selectedUnitType,
    setSelectedUnitType,
    region,
    setRegion,
    activityCategory,
    setActivityCategory,
    urlState,
    navigate,
  } = useDrillDownData();
  // The measures shown, "count" and variable codes, and the primary one the bars show (ppvxg2,
  // owner 2026-11-28 14:06). They live in the address with the rest of the state; they redraw
  // the same selection, so they replace the history entry rather than add one.
  const primaryKey = urlState.measure;
  const shownKeys = urlState.shown;
  const setPrimaryKey = (measure: string) => navigate({ measure, shown: [measure] }, "replace");
  const setShownKeys = (shown: string[]) => navigate({ shown }, "replace");

  const { statDefinitions } = useBaseData();
  const { selectedTimeFrame } = useTimeFrame();

  useGuardedEffect(
    () => {
      // Pinpoint: The intermittent "hoverPoint" error in Highcharts is a classic
      // race condition. It occurs if a chart is created *before* all its required
      // modules (like 'drilldown') have finished loading. The chart instance ends
      // up in an incomplete or unstable state.
      // The fix is to ensure the modules are fully loaded before we attempt to
      // render any chart components. We use a state flag (`highchartsModulesLoaded`)
      // that is set to true only after the dynamic imports have resolved. The JSX
      // then uses this flag to conditionally render the charts or a skeleton.
      Promise.all([
        import("highcharts/modules/drilldown"),
        import("highcharts/modules/accessibility"),
        // export-data extends Exporting, so it must load after exporting resolves.
        import("highcharts/modules/exporting").then(
          () => import("highcharts/modules/export-data")
        ),
      ]).then(() => {
        setHighchartsModulesLoaded(true);
      });
    },
    [],
    "ReportsPageClient:importHighchartsModules"
  );

  const unitTypeLabel = useMemo(
    () => getUnitTypeLabel(selectedUnitType) ?? "Units",
    [selectedUnitType]
  );

  const selectedYear = selectedTimeFrame?.valid_on
    ? new Date(selectedTimeFrame.valid_on).getFullYear()
    : null;

  const formatBreadcrumbTrail = (
    points: DrillDownPoint[] | null | undefined
  ) =>
    points && points.length > 0
      ? points.map((point) => `${point.path} - ${point.name}`).join(" > ")
      : null;

  const regionTrail = formatBreadcrumbTrail(drillDown?.breadcrumb.region);

  const baseSubtitleLine = joinSubtitleParts([
    unitTypeLabel,
    selectedYear !== null ? `Year: ${selectedYear}` : null,
  ]);

  // Region/activity each get their own line once either is active — a long
  // trail crammed onto one " · "-joined line is hard to read. With no active
  // filter there's nothing to break out, so it stays a single line.
  const hasActiveDrilldownFilter =
    Boolean(regionTrail) || Boolean(activityCategory);

  const filterSubtitle = hasActiveDrilldownFilter
    ? [
        baseSubtitleLine,
        `<b>Region:</b> ${regionTrail ?? "All"}`,
        `<b>Activity:</b> ${
          activityCategory
            ? `${activityCategory.path} - ${activityCategory.name}`
            : "All"
        }`,
      ].join("<br/>")
    : baseSubtitleLine;

  // Every measure the page can show: the number of units, then the variables that add up over
  // units (int and float).
  const allMeasures = useMemo<Measure[]>(
    () => [
      { key: "count", label: unitTypeLabel },
      ...statDefinitions
        .filter((d) => d.code && (d.type === "int" || d.type === "float"))
        .map((d) => ({ key: d.code!, label: d.name ?? d.code! })),
    ],
    [statDefinitions, unitTypeLabel]
  );
  // The shown measures, the primary first, then the others in the order they were added.
  const measures = useMemo<Measure[]>(() => {
    const byKey = new Map(allMeasures.map((m) => [m.key, m]));
    const primary = byKey.get(primaryKey) ?? allMeasures[0];
    const others = shownKeys.filter((k) => k !== primary.key).flatMap((k) => byKey.get(k) ?? []);
    return [primary, ...others];
  }, [allMeasures, primaryKey, shownKeys]);
  const primary = measures[0];
  // The bars' axis title says what a bar measures.
  const primaryTitle = primary.key === "count" ? `Number of ${unitTypeLabel}` : primary.label;
  // Search's order for the units behind the figures: largest first by the variable shown.
  const searchOrder = primary.key === "count" ? null : unitOrderParam(primary.key, "desc");
  // A region with no parts is the lowest level: its one bar is the region itself, as the map
  // shows its one circle (owner 2026-11-28 14:55: the bars were empty there).
  const isLowestRegion = !!region && !!drillDown && !(drillDown.available.region?.length);
  const regionBars = useMemo<DrillDownPoint[]>(
    () =>
      isLowestRegion && region && drillDown
        ? [{ ...region, count: drillDown.stats.count, stats_summary: drillDown.stats.stats_summary, has_children: false }]
        : (drillDown?.available.region ?? []),
    [isLowestRegion, region, drillDown]
  );

  // Calculate max values only for unfiltered top-level data
  useGuardedEffect(
    () => {
      if (
        drillDown &&
        drillDown.unit_type === selectedUnitType &&
        !region &&
        !activityCategory
      ) {
        setMaxStatValuesNoFiltering((prevMaxValues) => {
          const newMaxValues = { ...prevMaxValues };
          allMeasures.forEach(({ key }) => {
            const regionMax = Math.max(
              0,
              ...(drillDown.available.region?.map((point) => valueOf(point, key)) || [])
            );
            const categoryMax = Math.max(
              0,
              ...(drillDown.available.activity_category?.map((point) => valueOf(point, key)) || [])
            );
            newMaxValues[`${selectedUnitType}::${key}`] = { region: regionMax, activity: categoryMax };
          });
          return newMaxValues;
        });
      }
    },
    [drillDown, region, activityCategory, allMeasures, selectedUnitType],
    "ReportsPageClient:calculateMaxValues"
  );

  return (
    <div className="mx-auto flex w-full max-w-5xl flex-col px-2">
      <h1 className="mb-3 text-center text-2xl">Statbus Data Drilldown</h1>
      <p className="mb-4 text-center text-gray-600">
        Gain data insights by drilling through the bar charts below
      </p>
      <div className="w-full space-y-1">
        <div className="flex flex-col p-2">
          <UnitTypeTabs
            value={selectedUnitType}
            onValueChange={setSelectedUnitType}
          />
        </div>
        <div className="space-y-8 p-2">
          <MeasurePicker
            measures={allMeasures}
            selected={shownKeys}
            primary={primary.key}
            onSelected={setShownKeys}
            onPrimary={setPrimaryKey}
          />
          <div className="space-y-6 bg-gray-50 p-4" data-drilldown-region-panel="">
            {drillDown ? (
              <>
                <div className="flex items-start justify-between gap-2">
                  <div className="min-w-0 flex-1">
                    <BreadCrumb
                      topLevelText="All Regions"
                      points={drillDown.breadcrumb.region}
                      selected={region}
                      onSelect={setRegion}
                    />
                    <WithinNote kind="activity" point={activityCategory} onClear={() => setActivityCategory(null)} />
                  </div>
                  <div className="flex shrink-0 items-center gap-3">
                    {hasActiveDrilldownFilter && (
                      <div className="flex items-center gap-1.5">
                        <Label
                          htmlFor="scale-region-to-selection"
                          className="text-xs text-gray-500"
                        >
                          Scale to selection
                        </Label>
                        <Switch
                          id="scale-region-to-selection"
                          checked={scaleRegionToSelection}
                          onCheckedChange={setScaleRegionToSelection}
                        />
                      </div>
                    )}
                  </div>
                </div>
                {highchartsModulesLoaded ? (
                  <>
                    <DrillDownChart
                      points={regionBars}
                      onSelect={setRegion}
                      variable={primary.key}
                      title={primaryTitle}
                      maxTopLevelValue={
                        scaleRegionToSelection
                          ? undefined
                          : maxStatValuesNoFiltering[
                              `${selectedUnitType}::${primary.key}`
                            ]?.region
                      }
                      categoryHeader="Region"
                      onChartReady={setRegionChart}
                    />
                    {/* Below the chart, at the left, apart from the scale switch above (owner
                        2026-11-28 14:24). */}
                    <ChartExportButton
                      chart={regionChart}
                      title={primaryTitle}
                      subtitle={filterSubtitle}
                      hasActiveFilter={hasActiveDrilldownFilter}
                      filenameBase={buildChartExportFilenameBase(
                        "drilldown_by_region",
                        selectedUnitType,
                        selectedYear
                      )}
                    />
                  </>
                ) : (
                  <Skeleton className="w-full h-[200px]" />
                )}
              </>
            ) : isLoading ? (
              <div className="space-y-3">
                <Skeleton className="h-5 w-32" />
                <Skeleton className="w-full h-[200px]" />
              </div>
            ) : null}
          </div>
          <div className="bg-gray-50 p-6">
            {drillDown ? (
              <>
                <div className="flex items-start justify-between gap-2">
                  <div className="min-w-0 flex-1">
                    <BreadCrumb
                      topLevelText="All Activity Categories"
                      points={drillDown.breadcrumb.activity_category}
                      selected={activityCategory}
                      onSelect={setActivityCategory}
                    />
                    <WithinNote kind="region" point={region} onClear={() => setRegion(null)} />
                  </div>
                  <div className="flex shrink-0 items-center gap-3">
                    {hasActiveDrilldownFilter && (
                      <div className="flex items-center gap-1.5">
                        <Label
                          htmlFor="scale-activity-to-selection"
                          className="text-xs text-gray-500"
                        >
                          Scale to selection
                        </Label>
                        <Switch
                          id="scale-activity-to-selection"
                          checked={scaleActivityToSelection}
                          onCheckedChange={setScaleActivityToSelection}
                        />
                      </div>
                    )}
                  </div>
                </div>
                {highchartsModulesLoaded ? (
                  <>
                    <DrillDownChart
                      points={drillDown.available.activity_category}
                      onSelect={setActivityCategory}
                      variable={primary.key}
                      title={primaryTitle}
                      maxTopLevelValue={
                        scaleActivityToSelection
                          ? undefined
                          : maxStatValuesNoFiltering[
                              `${selectedUnitType}::${primary.key}`
                            ]?.activity
                      }
                      categoryHeader="Activity Category"
                      onChartReady={setActivityChart}
                    />
                    <ChartExportButton
                      chart={activityChart}
                      title={primaryTitle}
                      subtitle={filterSubtitle}
                      hasActiveFilter={hasActiveDrilldownFilter}
                      filenameBase={buildChartExportFilenameBase(
                        "drilldown_by_activity",
                        selectedUnitType,
                        selectedYear
                      )}
                    />
                  </>
                ) : (
                  <Skeleton className="w-full h-[200px]" />
                )}
              </>
            ) : isLoading ? (
              <div className="space-y-3">
                <Skeleton className="h-5 w-48" />
                <Skeleton className="w-full h-[200px]" />
              </div>
            ) : null}
          </div>
          {/* Below both drilldowns, the ways from the selection to its units (owner 2026-11-28
              21:07): Reports → Map shows them by region or as the top units, with the same unit
              type, region and activity as filters it can widen; Statistical Units lists them all
              in Search. */}
          <div className="flex flex-wrap items-center justify-end gap-2 bg-gray-50 p-6" data-drilldown-units-section="">
            <Button asChild variant="outline">
              <Link
                href={mapHref({
                  unitType: selectedUnitType,
                  regionPath: region?.path ?? null,
                  activityPath: activityCategory?.path ?? null,
                  variable: primary.key,
                })}
                data-drilldown-map=""
              >
                <MapIcon className="mr-1.5 h-4 w-4" />
                Map
              </Link>
            </Button>
            <SearchLink
              region={region}
              activityCategory={activityCategory}
              unitType={selectedUnitType}
              order={searchOrder}
            />
          </div>
        </div>
      </div>
    </div>
  );
}
