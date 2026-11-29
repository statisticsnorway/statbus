"use client";

import { useMemo } from "react";
import { useAtomValue, useSetAtom } from "jotai";
import { ChartBarBig, ListTree, Map as MapIcon, X } from "lucide-react";
import {
  fetchSearchPageDataAtom,
  searchPageDataAtom,
  searchPageDataReadyAtom,
} from "@/atoms/search";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { OptionsFilter } from "@/app/search/components/options-filter";
import { ACTIVE_FILTER_LOOK } from "@/app/search/components/table-toolbar";
import type { SearchFilterOption } from "@/app/search/search";
import { Button } from "@/components/ui/button";
import { ViewToggle, type ViewOption } from "@/components/view-toggle";
import { drilldownViewHref } from "@/app/reports/drilldown/drilldown-url";
import { mapViewHref, type MapExtras } from "@/app/reports/map/map-url";
import {
  FILTER_KEYS,
  NO_FILTERS,
  pickFilter,
  type FilterKey,
  type ReportsFilters,
  type ReportsView,
} from "./reports-filters";

/** What each filter is called, in the bar's order. */
const FILTER_TITLES: Record<FilterKey, string> = {
  regionPath: "Region",
  activityPath: "Activity",
  sectorPath: "Sector",
  legalFormCode: "Legal form",
  statusCode: "Status",
  countryId: "Country",
};

/**
 * The filters' choices: Search's own lookup lists, read once and shared with Search, as options in
 * the address's value form (a path, a code, a country id).
 */
export function useReportsFilterOptions() {
  const lookups = useAtomValue(searchPageDataAtom);
  const lookupsReady = useAtomValue(searchPageDataReadyAtom);
  const fetchLookups = useSetAtom(fetchSearchPageDataAtom);
  useGuardedEffect(
    () => {
      if (!lookupsReady) void fetchLookups();
    },
    [lookupsReady, fetchLookups],
    "ReportsFilters:fetchLookups"
  );
  const options = useMemo<Record<FilterKey, SearchFilterOption[]>>(() => {
    const option = (
      label: string,
      value: string,
      humanReadableValue = label
    ) => ({ label, value, humanReadableValue });
    return {
      regionPath: lookups.allRegions.map((r) =>
        option(`${r.code ?? ""} ${r.name}`.trim(), r.path as string)
      ),
      // An activity section (C, L) has no code of its own in the lookup; its path names it.
      activityPath: lookups.allActivityCategories.map((a) =>
        option(`${a.code || a.path} ${a.name}`, a.path as string)
      ),
      sectorPath: lookups.allSectors.map((s) =>
        option(`${s.code ?? ""} ${s.name}`.trim(), s.path as string)
      ),
      legalFormCode: lookups.allLegalForms.map((l) =>
        option(`${l.code} ${l.name}`, l.code as string)
      ),
      statusCode: lookups.allStatuses.map((s) => option(s.name!, s.code!)),
      countryId: lookups.allCountries
        .filter((c) => c.id != null)
        .map((c) =>
          option(`${c.name} (${c.iso_2})`, String(c.id), c.name ?? String(c.id))
        ),
    };
  }, [lookups]);
  return { lookups, options };
}

/** One filter in force, read as words: "Region 46 Vestland". */
export interface FilterChip {
  key: FilterKey;
  label: string;
}

/**
 * The filters in force, read as one sentence: every one narrows the units (AND). A chart's
 * download names them, so the picture says which units it shows.
 */
export function filterChips(
  filters: ReportsFilters,
  options: Record<FilterKey, SearchFilterOption[]>
): FilterChip[] {
  return FILTER_KEYS.flatMap((key) => {
    const value = filters[key];
    if (!value) return [];
    const name =
      options[key].find((o) => o.value === value)?.humanReadableValue ?? value;
    return [{ key, label: `${FILTER_TITLES[key]} ${name}` }];
  });
}

/**
 * The Insight reports' one filter bar (c71es0): a picker per filter, Search's own popover and look
 * (owner 2026-11-28 16:38: the full value with an ✕ on each), and Clear filters while any is set.
 * Picking sets a filter, picking it again lifts it. Every view of the units shows the same bar, so
 * what narrows the units is always in sight and in one place.
 */
export function ReportsFilterBar({
  filters,
  options,
  onChange,
}: {
  readonly filters: ReportsFilters;
  readonly options: Record<FilterKey, SearchFilterOption[]>;
  readonly onChange: (patch: Partial<ReportsFilters>) => void;
}) {
  const anySet = FILTER_KEYS.some((key) => filters[key]);
  return (
    <div
      className={`flex flex-wrap items-center gap-2 ${ACTIVE_FILTER_LOOK}`}
      data-reports-filters=""
    >
      {FILTER_KEYS.map((key) => (
        <span key={key} className="contents" data-reports-filter={key}>
          <OptionsFilter
            className="p-2"
            title={FILTER_TITLES[key]}
            options={options[key]}
            selectedValues={filters[key] ? [filters[key]] : []}
            onToggle={({ value }) =>
              onChange({ [key]: pickFilter(filters, key, value)[key] })
            }
            onReset={() => onChange({ [key]: null })}
          />
        </span>
      ))}
      {/* As Search's Clear filters (reset-filter-button.tsx): a quiet text button, shown only
          while a filter narrows the units. */}
      {anySet && (
        <Button
          type="button"
          variant="ghost"
          size="sm"
          className="h-9 px-2 text-gray-600 hover:text-gray-900"
          onClick={() => onChange(NO_FILTERS)}
          data-reports-clear-filters=""
        >
          <X className="h-4 w-4" />
          Clear filters
        </Button>
      )}
    </div>
  );
}

/**
 * The three views of the same units (c71es0, owner 2026-11-29 19:59, 20:02): the Drilldown by
 * region and activity, the Map by region, Top Units by the largest units. A view is its own page,
 * so the toggle is a menu click that keeps every filter, as Search's List | Map is: the Reports
 * menu starts a report afresh, the toggle shows the same units another way. What one view measures
 * by goes with it (the Drilldown's measure is the Map's variable). Each option is a link, so Back
 * returns to the view before.
 */
export function ReportsViewToggle({
  view,
  filters,
  variable,
  keep,
}: {
  readonly view: ReportsView;
  readonly filters: ReportsFilters;
  /** What the current view measures by: "count" or a variable code. */
  readonly variable: string | null;
  /** The Map's and Top Units' own choices, kept between those two (the columns shown, the order). */
  readonly keep?: MapExtras;
}) {
  const options: ViewOption<ReportsView>[] = [
    {
      view: "drilldown",
      label: "Drilldown",
      Icon: ListTree,
      href: drilldownViewHref(filters, variable),
    },
    {
      view: "map",
      label: "Map",
      Icon: MapIcon,
      href: mapViewHref("map", filters, variable, keep),
    },
    {
      view: "top",
      label: "Top Units",
      Icon: ChartBarBig,
      href: mapViewHref("top", filters, variable, keep),
    },
  ];
  return (
    <ViewToggle
      options={options}
      current={view}
      label="Show the units as"
      dataName="reports-view"
    />
  );
}
