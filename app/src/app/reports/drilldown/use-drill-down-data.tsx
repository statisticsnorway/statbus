"use client";
import { DrillDown, DrillDownPoint } from "@/app/reports/types/drill-down";
import { useCallback, useMemo, useRef } from "react";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import { useTimeFrame } from '@/atoms/app-derived';
import { fetchWithAuthRefresh } from "@/context/RestClientStore";
import { useSWRWithAuthRefresh, JwtExpiredError } from "@/hooks/use-swr-with-auth-refresh";
import { drilldownUrl, readDrilldownUrl, type DrilldownUrlState } from "./drilldown-url";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { useAtomValue } from "jotai";
import { searchPageDataAtom } from "@/atoms/search";
import { facetFilterParams, filterIds } from "@/app/reports/reports-filters";

/**
 * The Drilldown's state and its answer. The state lives in the address (owner 2026-11-28 16:55):
 * a step of the drill (unit type, region, activity) or a filter is a new history entry, so Back
 * steps back; what the bars measure replaces the current entry, so Back does not walk through
 * every toggle. The figures are for the units under every one of the Insight reports' shared
 * filters (c71es0).
 */
export const useDrillDownData = () => {
  const { selectedTimeFrame } = useTimeFrame();
  const router = useRouter();
  const pathname = usePathname();
  const searchParams = useSearchParams();
  const state = useMemo(() => readDrilldownUrl(new URLSearchParams(searchParams.toString())), [searchParams]);
  // Search's lookups, which ReportsFilterBar reads once for the page: the codes' ids.
  const lookups = useAtomValue(searchPageDataAtom);

  // The state the next change builds on: the address's, or the one a change earlier in the same
  // moment asked for: two changes in one moment, each built from the address, would undo each
  // other.
  const latest = useRef(state);
  useGuardedEffect(
    () => {
      latest.current = state;
    },
    [state],
    "useDrillDownData:latest"
  );

  /** Moves to a new state: a step pushes a history entry, a change of presentation replaces it. */
  const navigate = useCallback(
    (patch: Partial<DrilldownUrlState>, how: "push" | "replace") => {
      const next = { ...latest.current, ...patch };
      latest.current = next;
      const target = drilldownUrl(pathname, next);
      if (how === "push") router.push(target, { scroll: false });
      else router.replace(target, { scroll: false });
    },
    [pathname, router]
  );

  const validOn = selectedTimeFrame?.valid_on ?? null;
  const urlSearchParams = useMemo(() => {
    // The function takes the legal form and status by id; null while their codes are looked up,
    // since a request without them would be for more units than the address names.
    const ids = filterIds(state, lookups);
    if (!validOn || !ids) return null;
    // The page shows the region and activity branches, so only those are computed (4mbvvw): at
    // Norway's top level about half the time of all six.
    return facetFilterParams(state, validOn, ids, "{region,activity_category}");
  }, [state, lookups, validOn]);

  // Don't fetch until the time frame (and any code's id) is known: a request without them is
  // thrown away when they arrive. Read straight from /rest: the function needs no server-side work.
  const swrKey = urlSearchParams
    ? `/rest/rpc/statistical_unit_facet_drilldown?${urlSearchParams.toString()}`
    : null;

  const fetcher = async (url: string): Promise<{ url: string; answer: DrillDown }> => {
    const response = await fetchWithAuthRefresh(url);

    if (response.status === 401) {
      const text = await response.text();
      if (text.includes("JWT expired") || text.includes("PGRST301")) {
        throw new JwtExpiredError();
      }
      throw new Error(`Unauthorized: ${text}`);
    }

    if (!response.ok) {
      throw new Error(`HTTP error! status: ${response.status}`);
    }

    return { url, answer: (await response.json()) as DrillDown };
  };

  const swrResponse = useSWRWithAuthRefresh<{ url: string; answer: DrillDown }>(
    swrKey,
    fetcher,
    {
      keepPreviousData: true,
      revalidateOnFocus: false,
    },
    "useDrillDownData"
  );

  // The answer shown, kept while the next is read (keepPreviousData), and whether it is the answer
  // for the address as it is now: only that one can stand for the filters' top level.
  const drillDown = swrResponse.data?.answer;
  const isCurrent = !!swrKey && swrResponse.data?.url === swrKey;
  const isLoading = !swrResponse.data && !swrResponse.error;

  // The address holds only paths; the answer's trail names them. While the next answer is read,
  // a path not yet in the trail stands for itself.
  const pointFor = (path: string | null, trail: DrillDownPoint[] | null | undefined): DrillDownPoint | null =>
    path
      ? (trail?.find((p) => p.path === path) ??
        ({ path, name: path, code: "", label: "", count: 0, stats_summary: {}, has_children: false } as unknown as DrillDownPoint))
      : null;
  const region = useMemo(
    () => pointFor(state.regionPath, drillDown?.breadcrumb.region),
     
    [state.regionPath, drillDown?.breadcrumb.region]
  );
  const activityCategory = useMemo(
    () => pointFor(state.activityPath, drillDown?.breadcrumb.activity_category),
     
    [state.activityPath, drillDown?.breadcrumb.activity_category]
  );

  const setRegion = useCallback(
    (p: DrillDownPoint | null) => navigate({ regionPath: p?.path ?? null }, "push"),
    [navigate]
  );
  const setActivityCategory = useCallback(
    (p: DrillDownPoint | null) => navigate({ activityPath: p?.path ?? null }, "push"),
    [navigate]
  );
  // Another unit type keeps every filter, as on the Map: the filters are shared by the Insight
  // views (c71es0), so the same choice cannot mean "keep" on one and "lift" on another.
  const setSelectedUnitType = useCallback(
    (unitType: UnitType) => navigate({ unitType }, "push"),
    [navigate]
  );

  return {
    drillDown,
    isCurrent,
    isLoading,
    selectedUnitType: state.unitType,
    setSelectedUnitType,
    region,
    setRegion,
    activityCategory,
    setActivityCategory,
    urlState: state,
    navigate,
  };
};
