"use client";
import { Info } from "lucide-react";
import RegionOptions from "@/app/search/filters/region/region-options";
import { useSearchPageData } from "@/atoms/search";
import { regionFilterOptions } from "@/app/search/filters/filter-options";
import { missingRegionNote, useMissingRegionCodes } from "@/app/regions/missing-region-codes";

/**
 * The Region filter: Missing (units with no region), then the regions units use (region_used). A
 * code the region list stores as no region (public.region_kind missing, 5necw2) is never a unit's
 * region, so it is not offered; Missing's ⓘ names those codes, as a unit's empty Region does.
 */
export default function RegionFilter() {
  const { allRegions } = useSearchPageData();
  const note = missingRegionNote(useMissingRegionCodes());

  return (
    <RegionOptions
      options={[
        {
          label: "Missing",
          value: null,
          humanReadableValue: "Missing",
          className: "bg-orange-200",
          info: note ? (
            <span
              className="inline-flex items-center text-gray-500"
              title={`Units with no region. ${note}`}
              aria-label={`Units with no region. ${note}`}
              data-region-missing-info=""
            >
              <Info className="h-4 w-4" />
            </span>
          ) : undefined,
        },
        ...regionFilterOptions(allRegions ?? []),
      ]}
    />
  );
}
