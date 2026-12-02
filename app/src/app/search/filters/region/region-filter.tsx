"use client";
import RegionOptions from "@/app/search/filters/region/region-options";
import { useSearchPageData } from "@/atoms/search";
import { regionFilterOptions } from "@/app/search/filters/filter-options";

export default function RegionFilter() {
  const { allRegions } = useSearchPageData();

  return (
    <RegionOptions
      options={[
        {
          label: "Missing",
          value: null,
          humanReadableValue: "Missing",
          className: "bg-orange-200",
        },
        ...regionFilterOptions(allRegions ?? []),
      ]}
    />
  );
}
