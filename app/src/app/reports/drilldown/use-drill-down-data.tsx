"use client";
import { DrillDown, DrillDownPoint } from "@/app/reports/types/drill-down";
import { useCallback, useMemo, useRef } from "react";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import { useTimeFrame } from '@/atoms/app-derived';
import { fetchWithAuthRefresh } from "@/context/RestClientStore";
import { useSWRWithAuthRefresh, JwtExpiredError } from "@/hooks/use-swr-with-auth-refresh";
import { drilldownUrl, readDrilldownUrl, type DrilldownUrlState } from "./drilldown-url";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";

/**
 * The Drilldown's state and its answer. The state lives in the address (owner 2026-11-28 16:55):
 * a step of the drill (unit type, region, activity) is a new history entry, so Back steps back;
 * how it is drawn (bars or map, the measures) replaces the current entry, so Back does not walk
 * through every toggle.
 */
export const useDrillDownData = () => {
  const { selectedTimeFrame } = useTimeFrame();
  const router = useRouter();
  const pathname = usePathname();
  const searchParams = useSearchParams();
  const state = useMemo(() => readDrilldownUrl(new URLSearchParams(searchParams.toString())), [searchParams]);

  // The state the next change builds on: the address's, or the one a change earlier in the same
  // moment asked for. One click can change two things (a measure's name sets the primary and the
  // measures shown); built each from the address, the second change would undo the first.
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

  const urlSearchParams = new URLSearchParams();
  if (state.regionPath) urlSearchParams.set("region_path", state.regionPath);
  if (state.activityPath) urlSearchParams.set("activity_category_path", state.activityPath);
  if (selectedTimeFrame?.valid_on) {
    urlSearchParams.set("valid_on", selectedTimeFrame.valid_on);
  }
  // The page shows the region and activity branches, so only those are computed (4mbvvw): at
  // Norway's top level about half the time of all six.
  urlSearchParams.set("facets", "{region,activity_category}");
  urlSearchParams.set("unit_type", state.unitType);

  // Don't fetch until time frame is ready — avoids a wasted ~5s request
  // with no valid_on that gets thrown away when selectedTimeFrame arrives.
  // Read straight from /rest: the function needs no server-side work.
  const swrKey = selectedTimeFrame?.valid_on
    ? `/rest/rpc/statistical_unit_facet_drilldown?${urlSearchParams.toString()}`
    : null;

  const fetcher = async (url: string) => {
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

    return response.json();
  };

  const swrResponse = useSWRWithAuthRefresh<DrillDown>(
    swrKey,
    fetcher,
    {
      keepPreviousData: true,
      revalidateOnFocus: false,
    },
    "useDrillDownData"
  );

  const drillDown = swrResponse.data;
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
  // Another unit type starts the drill over: its regions and activities are counted afresh.
  const setSelectedUnitType = useCallback(
    (unitType: UnitType) => navigate({ unitType, regionPath: null, activityPath: null }, "push"),
    [navigate]
  );

  return {
    drillDown,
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
