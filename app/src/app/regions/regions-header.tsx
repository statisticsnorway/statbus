"use client";

import type { ReactNode } from "react";
import { List as ListIcon, Map as MapIcon } from "lucide-react";
import { ViewToggle } from "@/components/view-toggle";

/**
 * The Regions header, the same on its list and its map (owner 2026-11-23, z2qt08): the title
 * centred, and on the right the List | Map toggle with the view shown marked (em68v2, owner
 * 2026-11-29 18:41), the same toggle as Search's and Reports → Map's. The map puts its region
 * trail (World › Norway › Trøndelag) on the left. The list offers the map only in coordinates mode
 * with a centre to draw (`mapOffered`, owner 2026-11-26, 5yxn4w); otherwise there is one view and
 * no toggle. The map always offers the list.
 */
export function RegionsHeader({
  view,
  breadcrumb,
  mapOffered = true,
}: {
  view: "list" | "map";
  breadcrumb?: ReactNode;
  mapOffered?: boolean;
}) {
  return (
    <div className="relative mb-6 flex items-center justify-center lg:mb-12" data-regions-header="">
      {breadcrumb && <div className="absolute left-0 max-w-[35%]">{breadcrumb}</div>}
      <h1 className="text-center text-xl lg:text-2xl">Regions</h1>
      {(view === "map" || mapOffered) && (
        <div className="absolute right-0">
          <ViewToggle
            options={[
              { view: "list", label: "List", Icon: ListIcon, href: "/regions", title: "Show the regions as a list" },
              { view: "map", label: "Map", Icon: MapIcon, href: "/regions/map", title: "Show the regions on a map" },
            ]}
            current={view}
            label="Show the regions as"
            dataName="regions-view"
          />
        </div>
      )}
    </div>
  );
}
