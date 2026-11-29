import { Button } from "@/components/ui/button";
import Link from "next/link";
import { Search } from "lucide-react";
import { reportsSearchHref, type ReportsFilters } from "@/app/reports/reports-filters";

/**
 * The selection's units in Search, named and drawn as the top bar's "Statistical Units" entry is
 * (owner 2026-11-28 15:28: the button says where it goes, as the menu does): every one of the
 * Insight reports' filters (c71es0), the drill's region and activity among them, and, when a
 * variable is shown, ordered by it as the Drilldown orders its units, so the list opens on the
 * units that make the total.
 */
export const SearchLink = ({
  filters,
  order,
}: {
  readonly filters: ReportsFilters;
  /** Search's order parameter, e.g. "employees.desc.nullslast"; none for the number of units. */
  readonly order?: string | null;
}) => (
  // Outline, as Download chart beside it: dark fill marks what is picked on these pages (the unit
  // type's tab, the measure, the view), so a way out is not dark (owner 2026-11-29 09:01).
  <Button asChild variant="outline">
    <Link href={reportsSearchHref(filters, order)} data-drilldown-search="">
      <Search className="mr-1.5 h-4 w-4" />
      Statistical Units
    </Link>
  </Button>
);
