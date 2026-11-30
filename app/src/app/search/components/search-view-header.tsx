"use client";

import type { ReactNode } from "react";
import { useSearchParams } from "next/navigation";
import { List as ListIcon, Map as MapIcon } from "lucide-react";
import { ViewToggle } from "@/components/view-toggle";

/**
 * The search's header, the same on its list and its map (5nq78t, owner 2026-11-26): the title
 * centred, and at the right edge the List | Map toggle with the view shown marked (em68v2, owner
 * 2026-11-29 08:52), the same toggle as Reports → Map's. The two views are one search: the switch
 * keeps the whole query. The map ignores the list's sort order and page (it counts by region;
 * owner 2026-11-26: ordering is inconsequential to a map) and carries them along, so List comes
 * back as it was left. The map puts its region trail on the left.
 */
export function SearchViewHeader({
  view,
  breadcrumb,
}: {
  view: "list" | "map";
  breadcrumb?: ReactNode;
}) {
  const searchParams = useSearchParams();
  const query = searchParams?.toString() ?? "";
  return (
    <div
      className="relative mb-6 flex items-center justify-center lg:mb-12"
      data-search-header=""
    >
      {breadcrumb && (
        <div className="absolute left-0 max-w-[35%]">{breadcrumb}</div>
      )}
      <h1 className="text-center text-xl lg:text-2xl">
        Search for statistical units
      </h1>
      <div className="absolute right-0">
        <ViewToggle
          options={[
            { view: "list", label: "List", Icon: ListIcon, href: query ? `/search?${query}` : "/search", title: "Show these units as a list" },
            { view: "map", label: "Map", Icon: MapIcon, href: query ? `/search/map?${query}` : "/search/map", title: "Show these units on a map, by region" },
          ]}
          current={view}
          label="Show the units as"
          dataName="search-view"
        />
      </div>
    </div>
  );
}
