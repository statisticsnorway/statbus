"use client";

/**
 * Base Data Atoms and Hooks
 *
 * This file contains atoms and hooks for fetching and managing fundamental
 * application data that is relatively static and used across many features,
 * such as statistical definitions, external identifier types, and time contexts.
 */

import { atom } from "jotai";
import { loadable, selectAtom, atomWithStorage } from "jotai/utils";
import { isEqual } from "moderndash";
import { useAtomValue, useSetAtom } from "jotai";
import { atomWithRefresh } from "jotai/utils";
import { useCallback } from "react";

import type { Database, Tables } from "@/lib/database.types";
import { describeError } from "@/lib/error-format";
import { createTabTimeFrameAtoms, framesAreStale, localDay } from "@/lib/time-frame-selection";
import { restClientAtom } from "./rest-client";
import { authStatusUnstableDetailsAtom } from "./auth";

// ============================================================================
// LOCALSTORAGE CACHING FOR MENU STATE
// ============================================================================

const STORAGE_KEY_HAS_STATISTICAL_UNITS = "statbus:hasStatisticalUnits";

/**
 * Read the cached hasStatisticalUnits value from localStorage.
 * Returns null if not found or on SSR.
 */
function getCachedHasStatisticalUnits(): boolean | null {
  if (typeof window === "undefined") return null;
  try {
    const cached = localStorage.getItem(STORAGE_KEY_HAS_STATISTICAL_UNITS);
    if (cached === "true") return true;
    if (cached === "false") return false;
    return null;
  } catch {
    return null;
  }
}

/**
 * Write the hasStatisticalUnits value to localStorage.
 */
function setCachedHasStatisticalUnits(value: boolean): void {
  if (typeof window === "undefined") return;
  try {
    localStorage.setItem(
      STORAGE_KEY_HAS_STATISTICAL_UNITS,
      value ? "true" : "false"
    );
  } catch {
    // Ignore storage errors
  }
}

/**
 * Clear the cached hasStatisticalUnits value from localStorage.
 * Called when is_importing completes to force a fresh fetch.
 */
export function invalidateHasStatisticalUnitsCache(): void {
  if (typeof window === "undefined") return;
  try {
    localStorage.removeItem(STORAGE_KEY_HAS_STATISTICAL_UNITS);
  } catch {
    // Ignore storage errors
  }
}

// ============================================================================
// BASE DATA ATOMS - Replace BaseDataStore + BaseDataContext
// ============================================================================

export interface BaseData {
  statDefinitions: Tables<"stat_definition_enabled">[];
  externalIdentTypes: Tables<"external_ident_type_enabled">[];
  statbusUsers: Tables<"user">[];
  timeFrames: Tables<"time_frame">[];
  defaultTimeFrame: Tables<"time_frame"> | null;
  /**
   * The browser's day (localDay) when timeFrames was read; null before it was. A frame that moves
   * with the day is out of date once this is an earlier day (framesAreStale).
   */
  timeFramesReadOn: string | null;
  hasStatisticalUnits: boolean;
}

// Initial base data uses the cached value from localStorage for hasStatisticalUnits
// This allows the menu to render immediately on page load
const getInitialBaseData = (): BaseData => ({
  statDefinitions: [],
  externalIdentTypes: [],
  statbusUsers: [],
  timeFrames: [],
  defaultTimeFrame: null,
  timeFramesReadOn: null,
  hasStatisticalUnits: getCachedHasStatisticalUnits() ?? false,
});

const initialBaseData: BaseData = {
  statDefinitions: [],
  externalIdentTypes: [],
  statbusUsers: [],
  timeFrames: [],
  defaultTimeFrame: null,
  timeFramesReadOn: null,
  hasStatisticalUnits: false,
};

import { authStateForDataFetchingAtom } from "./auth";
import { isUserConsideredAuthenticatedForUIAtom } from "./auth";

// ...

// Explicitly type the return of the async function for atomWithRefresh
export const baseDataPromiseAtom = atomWithRefresh<Promise<BaseData>>(
  async (get): Promise<BaseData> => {
    const authState = get(authStateForDataFetchingAtom);
    const client = get(restClientAtom);

    // If a token refresh or an initial check is in progress, suspend. This prevents API
    // calls with an expired or unknown token. The atom will re-evaluate when the
    // auth machine's state changes.
    if (authState === "refreshing" || authState === "checking") {
      return new Promise<never>(() => {}); // Suspends the atom and any component that uses it
    }

    // Check for a stable authenticated state.
    if (authState !== "authenticated") {
      return initialBaseData;
    }

    if (!client) {
      // If the client is not ready, return the initial empty data.
      // The atom will be re-evaluated automatically by Jotai when restClientAtom changes.
      // Use cached value for hasStatisticalUnits to show menu optimistically
      return getInitialBaseData();
    }

    try {
      const [
        statDefinitionsResult,
        externalIdentTypesResult,
        statbusUsersResult,
        statisticalUnitResult,
        timeFramesResult,
      ] = await Promise.all([
        client.from("stat_definition_enabled").select(),
        client.from("external_ident_type_enabled").select(),
        client
          .from("user")
          .select()
          .order("last_sign_in_at", { ascending: false, nullsFirst: false })
          .order("id"), // Consider if all users are needed or just current user's info
        client.from("statistical_unit").select("unit_id").limit(1), // Check existence with minimal data fetch
        client.from("time_frame").select("*"), // Ordered by the view: live, relative, fixed
      ]);

      if (statDefinitionsResult.error)
        console.error(
          "Error fetching stat definitions:",
          statDefinitionsResult.error
        );
      if (externalIdentTypesResult.error)
        console.error(
          "Error fetching external ident types:",
          externalIdentTypesResult.error
        );
      if (statbusUsersResult.error)
        console.error(
          "Error fetching statbus users:",
          statbusUsersResult.error
        );
      if (statisticalUnitResult.error)
        console.error(
          "Error checking for statistical units:",
          statisticalUnitResult.error
        ); // This error might still occur if other issues arise, but the query itself is fixed.
      if (timeFramesResult.error)
        console.error(
          "Error fetching time frames:",
          timeFramesResult.error
        );

      // public.time_frame lists the live frame first; it is the default.
      const defaultTimeFrame: Tables<"time_frame"> | null =
        timeFramesResult.data?.[0] ?? null;

      // A failed check answers nothing about the data (e.g. PGRST003 when the
      // connection pool is busy): it keeps the last known answer instead of
      // reporting "no units", which would show every unit card as an exact 0
      // and remember it. Only a successful answer is cached.
      const hasStatisticalUnits = statisticalUnitResult.error
        ? (getCachedHasStatisticalUnits() ?? true)
        : !!(statisticalUnitResult.data && statisticalUnitResult.data.length > 0);

      if (!statisticalUnitResult.error) {
        setCachedHasStatisticalUnits(hasStatisticalUnits);
      }

      return {
        statDefinitions: statDefinitionsResult.data || [],
        externalIdentTypes: externalIdentTypesResult.data || [],
        statbusUsers: statbusUsersResult.data || [],
        timeFrames: timeFramesResult.data || [],
        defaultTimeFrame,
        timeFramesReadOn: timeFramesResult.error ? null : localDay(),
        hasStatisticalUnits,
      };
    } catch (error) {
      console.error("baseDataPromiseAtom: Failed to fetch base data:", error);
      return initialBaseData;
    }
  }
);

export const baseDataLoadableAtom = loadable(baseDataPromiseAtom);

/**
 * Performs a "good enough" deep comparison of two BaseData objects to check for meaningful changes.
 * It avoids full recursive comparison by creating a compound key from the array contents.
 */
function isBaseDataEqual(a: BaseData, b: BaseData): boolean {
  if (a === b) return true;
  if (!a || !b) return false;
  if (a.hasStatisticalUnits !== b.hasStatisticalUnits) return false;
  if (a.defaultTimeFrame?.ident !== b.defaultTimeFrame?.ident) return false;

  // Create a key from an array of objects using their primary identifiers.
  // This is more efficient than a full deep equal and robust enough for this data.
  const idKey = (
    arr: ReadonlyArray<{ id?: unknown; code?: unknown; ident?: unknown }>
  ) =>
    arr
      .map(
        (item) => item?.id ?? item?.code ?? item?.ident ?? JSON.stringify(item)
      )
      .join(",");

  if (idKey(a.statDefinitions) !== idKey(b.statDefinitions)) return false;
  if (idKey(a.externalIdentTypes) !== idKey(b.externalIdentTypes)) return false;
  if (idKey(a.statbusUsers) !== idKey(b.statbusUsers)) return false;
  // A frame keeps its ident while its name and period move with the calendar
  // (live and prev on 1 January), so frames compare on what they show.
  const frameKey = (frames: ReadonlyArray<Tables<"time_frame">>) =>
    frames.map((f) => `${f.ident}:${f.name}:${f.valid_from}:${f.valid_to}:${f.valid_on}`).join(",");
  if (frameKey(a.timeFrames) !== frameKey(b.timeFrames)) return false;
  // The day the frames were read: a new read on a later day is news even when the frames are the
  // same, or framesAreStale would ask again on every focus.
  if (a.timeFramesReadOn !== b.timeFramesReadOn) return false;

  return true;
}

function areBaseDataResultsEqual(
  a: BaseData & { loading: boolean; error: string | null },
  b: BaseData & { loading: boolean; error: string | null }
): boolean {
  if (a.loading !== b.loading) return false;
  if (a.error !== b.error) return false;
  return isBaseDataEqual(a, b);
}

const baseDataUnstableDetailsAtom = atom<
  BaseData & { loading: boolean; error: string | null }
>((get): BaseData & { loading: boolean; error: string | null } => {
  const loadableState = get(baseDataLoadableAtom);
  const isAuthenticatedForUI = get(isUserConsideredAuthenticatedForUIAtom);
  let result: BaseData & { loading: boolean; error: string | null };

  // Explicitly return initial data if not authenticated (from a UI perspective).
  // This makes the atom's behavior during logout transition crystal clear and robust,
  // preventing any possibility of showing stale data from a previous session.
  if (!isAuthenticatedForUI) {
    return { ...initialBaseData, loading: false, error: null };
  }

  switch (loadableState.state) {
    case "loading":
      // While loading, use the previous data if available (loadable provides this).
      // Fallback to initialBaseData if there's no previous data.
      const dataWhileLoading =
        (loadableState as { data?: BaseData }).data ?? initialBaseData;
      result = { ...dataWhileLoading, loading: true, error: null };
      break;
    case "hasError":
      const error = loadableState.error;
      result = {
        ...initialBaseData,
        loading: false,
        error: describeError(error),
      };
      break;
    case "hasData":
      result = { ...loadableState.data, loading: false, error: null };
      break;
    default: // Should not happen with loadable
      result = {
        ...initialBaseData,
        loading: false,
        error: "Unknown loadable state",
      };
  }

  // The "flap guard" logic has been removed from this atom. The flap is now
  // prevented at its source by the new, stabilized `isAuthenticatedAtom`.
  // This makes this atom much simpler and more direct.

  return result;
});

export const baseDataAtom = selectAtom(
  baseDataUnstableDetailsAtom,
  (v) => v,
  areBaseDataResultsEqual
);

// Derived atoms for individual data pieces
export const statDefinitionsAtom = selectAtom(
  baseDataAtom,
  (data) => data.statDefinitions,
  isEqual
);
export const externalIdentTypesAtom = selectAtom(
  baseDataAtom,
  (data) => data.externalIdentTypes,
  isEqual
);
export const statbusUsersAtom = selectAtom(
  baseDataAtom,
  (data) => data.statbusUsers,
  isEqual
);
export const timeFramesAtom = atom((get) => get(baseDataAtom).timeFrames);
export const defaultTimeFrameAtom = atom(
  (get) => get(baseDataAtom).defaultTimeFrame
);
// The time frame this tab shows (lib/time-frame-selection.ts): only its ident
// is stored, in this tab's sessionStorage under 'timeFrameIdent', so each tab
// keeps its own frame and a new tab opens on the live frame. The frame read is
// always the entry with that ident in this tab's own timeFramesAtom, else the
// default (live) frame, so its period and valid_on move with the tab's list
// and nothing is written when they do. Setting it takes a frame and stores its
// ident; RESET returns to the live frame.
const tabTimeFrame = createTabTimeFrameAtoms(
  () => sessionStorage,
  timeFramesAtom,
  defaultTimeFrameAtom
);
export const selectedTimeFrameIdentAtom = tabTimeFrame.identAtom;
export const selectedTimeFrameAtom = tabTimeFrame.selectedAtom;
export const hasStatisticalUnitsAtom = atom(
  (get) => get(baseDataAtom).hasStatisticalUnits
);

// Action to refresh base data
export const refreshBaseDataAtom = atom(null, (_get, set) => {
  // get is not used
  set(baseDataPromiseAtom);
});

/**
 * Reads the base data again when the tab's frames are out of date for the frame it shows
 * (framesAreStale: a later day, a live or relative frame), so a tab on the live frame comes back
 * on today after a night away (owner 2026-11-29 22:49). Called when the tab gets focus; on the
 * same day, or on a fixed frame, it reads nothing.
 */
export const refreshStaleTimeFramesAtom = atom(null, (get, set) => {
  if (framesAreStale(get(selectedTimeFrameAtom), get(baseDataAtom).timeFramesReadOn, localDay())) {
    set(baseDataPromiseAtom);
  }
});

// ============================================================================
// BASE DATA HOOKS - Replace BaseDataClient patterns
// ============================================================================

export const useBaseData = () => {
  const baseData = useAtomValue(baseDataAtom);
  const refreshBaseData = useSetAtom(refreshBaseDataAtom);

  return {
    ...baseData,
    refreshBaseData: useCallback(async () => {
      try {
        await refreshBaseData();
      } catch (error) {
        console.error("Failed to refresh base data:", error);
        throw error;
      }
    }, [refreshBaseData]),
  };
};
