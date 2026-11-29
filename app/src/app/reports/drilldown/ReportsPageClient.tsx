"use client";

import { useDrillDownData } from "@/app/reports/drilldown/use-drill-down-data";
import { useMemo, useState } from "react";
import type { Chart } from "highcharts";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { BreadCrumb } from "@/app/reports/drilldown/bread-crumb";
import { DrillDownChart } from "@/app/reports/drilldown/drill-down-chart";
import { SearchLink } from "@/app/reports/drilldown/search-link";
import { MeasureTabs } from "@/app/reports/drilldown/measure-tabs";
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
import { unitOrderParam } from "@/app/reports/drilldown/region-units";
import { UnderMenu } from "@/components/under-menu";
import { filtersOf } from "@/app/reports/reports-filters";
import { filterChips, ReportsFilterBar, ReportsViewToggle, useReportsFilterOptions } from "@/app/reports/reports-filter-bar";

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
    isCurrent,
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
  // The measure the bars show: "count" or a variable code (ppvxg2). It lives in the address with
  // the rest of the state; it redraws the same selection, so it replaces the history entry rather
  // than add one.
  const setPrimaryKey = (measure: string) => navigate({ measure }, "replace");
  // The Insight reports' shared filters (c71es0): a filter picked is a step, as a drill is.
  const { options: filterOptions } = useReportsFilterOptions();
  const filters = filtersOf(urlState);
  // The filters the panels do not drill, which narrow both: the top level the bars scale to is
  // theirs, and a downloaded chart names them.
  const otherFilterChips = filterChips({ ...filters, regionPath: null, activityPath: null }, filterOptions);
  const topLevelKey = JSON.stringify({ ...filters, regionPath: null, activityPath: null });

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
    ...otherFilterChips.map((c) => c.label),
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
  // The measure the bars show; an unknown one in the address falls back to the number of units.
  const primary = allMeasures.find((m) => m.key === urlState.measure) ?? allMeasures[0];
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

  // The bars' scale at the top level of the drill, the whole country and every activity under
  // the other filters, kept per those filters and measure, so drilling in shows a part against the
  // whole. Only the answer for the address as it is now counts: a kept answer of other filters
  // would set another top level's scale.
  useGuardedEffect(
    () => {
      if (drillDown && isCurrent && !region && !activityCategory) {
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
            newMaxValues[`${topLevelKey}::${key}`] = { region: regionMax, activity: categoryMax };
          });
          return newMaxValues;
        });
      }
    },
    [drillDown, isCurrent, region, activityCategory, allMeasures, topLevelKey],
    "ReportsPageClient:calculateMaxValues"
  );

  return (
    <div className="mx-auto flex w-full max-w-5xl flex-col px-2" data-reports-drilldown="">
      {/* The title centred and the view toggle under the menu (☰), as on the Map and Top Units
          (em68v2, c71es0); no subtitle, as the other pages have none (owner 2026-11-29 19:10). */}
      <header className="relative mb-3 flex items-center justify-center py-2" data-reports-drilldown-header="">
        <h1 className="text-center text-xl lg:text-2xl">Drilldown</h1>
        <UnderMenu>
          <ReportsViewToggle view="drilldown" filters={filters} variable={primary.key} />
        </UnderMenu>
      </header>
      <div className="w-full space-y-1">
        {/* The unit type and the measure on one line (owner 2026-11-28 22:38), two groups set
            apart quietly by a thin line (owner 2026-11-29 09:01, no labels 09:05). */}
        <div className="flex flex-wrap items-center gap-x-4 gap-y-2 p-2">
          <div data-drilldown-group="unit-type">
            <UnitTypeTabs
              value={selectedUnitType}
              onValueChange={setSelectedUnitType}
            />
          </div>
          <div className="hidden h-9 w-px bg-gray-200 sm:block" aria-hidden />
          <div data-drilldown-group="measure">
            <MeasureTabs measures={allMeasures} value={primary.key} onValueChange={setPrimaryKey} />
          </div>
        </div>
        {/* The Insight reports' one filter bar (c71es0): the panels below drill the region and
            activity it holds, so a bar clicked and a filter picked are the same choice. */}
        <div className="px-2">
          <ReportsFilterBar filters={filters} options={filterOptions} onChange={(patch) => navigate(patch, "push")} />
        </div>
        <div className="space-y-8 p-2">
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
                      within={{ kind: "activity", point: activityCategory, onClear: () => setActivityCategory(null) }}
                    />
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
                              `${topLevelKey}::${primary.key}`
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
                      within={{ kind: "region", point: region, onClear: () => setRegion(null) }}
                    />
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
                              `${topLevelKey}::${primary.key}`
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
          {/* Below both drilldowns, the way from their joint selection to its units in Search,
              right under the panels it belongs to, not in a card of its own (owner 2026-11-28
              21:07, 2026-11-29 08:24). The Map and Top Units of the same units are in the view
              toggle (c71es0). */}
          <div className="-mt-6 flex flex-wrap items-center justify-end gap-2" data-drilldown-units-section="">
            <SearchLink filters={filters} order={searchOrder} />
          </div>
        </div>
      </div>
    </div>
  );
}
