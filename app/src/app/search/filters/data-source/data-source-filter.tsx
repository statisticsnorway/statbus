"use client";
import DataSourceOptions from "@/app/search/filters/data-source/data-source-options";
import { useSearchPageData } from "@/atoms/search";
import { dataSourceFilterOptions } from "@/app/search/filters/filter-options";

export default function DataSourceFilter() {
  const { allDataSources } = useSearchPageData();

  return (
    <DataSourceOptions
      dataSources={allDataSources ?? []}
      options={dataSourceFilterOptions(allDataSources ?? [])}
    />
  );
}
