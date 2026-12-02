"use client";
import SectorOptions from "@/app/search/filters/sector/sector-options";
import { useSearchPageData } from "@/atoms/search";
import { sectorFilterOptions } from "@/app/search/filters/filter-options";

export default function SectorFilter() {
  const { allSectors } = useSearchPageData();

  return (
    <SectorOptions
      options={sectorFilterOptions(allSectors ?? [])}
    />
  );
}
