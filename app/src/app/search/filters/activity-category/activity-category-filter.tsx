"use client";
import ActivityCategoryOptions from "@/app/search/filters/activity-category/activity-category-options";
import { useSearchPageData } from "@/atoms/search";
import { activityCategoryFilterOptions } from "@/app/search/filters/filter-options";

export default function ActivityCategoryFilter() {
  const { allActivityCategories } = useSearchPageData();

  return (
    <ActivityCategoryOptions
      options={[
        {
          label: "Missing",
          value: null,
          humanReadableValue: "Missing",
          className: "bg-orange-200",
        },
        ...activityCategoryFilterOptions(allActivityCategories ?? []),
      ]}
    />
  );
}
