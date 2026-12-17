"use client";
import type { Enums } from "@/lib/database.types";
import {
  missingRegionNote,
  useMissingRegionCodes,
} from "./missing-region-codes";

/** How each kind of region code (public.region_kind) is named on screen. */
export const REGION_KIND_LABEL: Record<Enums<"region_kind">, string> = {
  regular: "Regular",
  auxiliary: "Auxiliary",
  missing: "Missing",
};

/**
 * What the three kinds mean, above the region list (5necw2), with the codes this list stores as no
 * region named, so a person reading a unit's "No region" can find why here too.
 */
export function RegionKindsExplained() {
  const missing = useMissingRegionCodes();
  const note = missingRegionNote(missing);
  return (
    <details
      open
      className="rounded-md border bg-gray-50 px-3 py-2 text-sm text-gray-700"
      data-region-kinds-explained=""
    >
      <summary className="cursor-pointer font-medium text-gray-900">
        What a region&apos;s kind means
      </summary>
      <dl className="mt-2 grid grid-cols-[auto_1fr] gap-x-3 gap-y-1">
        <dt className="font-medium">Regular</dt>
        <dd>
          A place on the map: a region of the country, or land outside its
          regions such as an island territory. It can have a centre.
        </dd>
        <dt className="font-medium">Auxiliary</dt>
        <dd>
          A real code that is no place on the map, such as the continental
          shelf, sea areas, air space or abroad. A unit given it has it as its
          region; it has no centre.
        </dd>
        <dt className="font-medium">Missing</dt>
        <dd data-region-kinds-missing="">
          The code that means the region is unknown. A unit given it is stored
          with no region, so it counts as missing a region and a search for no
          region finds it.{note ? ` ${note}` : ""}
        </dd>
      </dl>
      <p className="mt-2 text-xs text-gray-500">
        The region file sets each code&apos;s kind in its kind column; Download
        gives the file, with the kinds as a dropdown in Excel.
      </p>
    </details>
  );
}
