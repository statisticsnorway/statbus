import { DrillDownPoint } from "@/app/reports/types/drill-down";
import { Button } from "@/components/ui/button";
import Link from "next/link";
import { Search } from "lucide-react";
import {
  ACTIVITY_CATEGORY_PATH,
  REGION,
  UNIT_TYPE,
} from "@/app/search/filters/url-search-params";

/**
 * The Search list of the units behind the Drilldown's selection: its region, its activity, its
 * unit type, and, when a variable is shown, ordered by it as the Drilldown orders its units, so
 * the list opens on the units that make the total. Every way out to Search on the page uses this
 * one address (owner 2026-11-28 14:55: they point to the same thing).
 */
export function drilldownSearchHref({
  regionPath,
  activityPath,
  unitType,
  order,
}: {
  readonly regionPath: string | null;
  readonly activityPath: string | null;
  readonly unitType: UnitType;
  /** Search's order parameter, e.g. "employees.desc.nullslast"; none for the number of units. */
  readonly order?: string | null;
}): string {
  const searchParams = new URLSearchParams();
  if (regionPath) searchParams.set(REGION, regionPath);
  if (activityPath) searchParams.set(ACTIVITY_CATEGORY_PATH, activityPath);
  searchParams.set(UNIT_TYPE, unitType);
  if (order) searchParams.set("order", order);
  return `/search?${searchParams}`;
}

/**
 * The selection's units in Search, named and drawn as the top bar's "Statistical Units" entry is
 * (owner 2026-11-28 15:28: the button says where it goes, as the menu does).
 */
export const SearchLink = ({
  region,
  activityCategory,
  unitType,
  order,
}: {
  readonly region: DrillDownPoint | null;
  readonly activityCategory: DrillDownPoint | null;
  readonly unitType: UnitType;
  readonly order?: string | null;
}) => (
  // Outline, as Map and Download chart beside it: dark fill marks what is picked on these pages
  // (the unit type's tab, the measure, the view), so a way out is not dark (owner 2026-11-29 09:01).
  <Button asChild variant="outline">
    <Link
      href={drilldownSearchHref({
        regionPath: region?.path ?? null,
        activityPath: activityCategory?.path ?? null,
        unitType,
        order,
      })}
      data-drilldown-search=""
    >
      <Search className="mr-1.5 h-4 w-4" />
      Statistical Units
    </Link>
  </Button>
);
