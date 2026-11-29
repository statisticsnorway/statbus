import { Button } from "@/components/ui/button";
import { ArrowRight, X } from "lucide-react";
import { DrillDownPoint } from "@/app/reports/types/drill-down";

interface BreadCrumbProps {
  readonly topLevelText?: string;
  readonly points: DrillDownPoint[] | null;
  readonly selected: DrillDownPoint | null;
  readonly onSelect: (point: DrillDownPoint | null) => void;
  /**
   * The other panel's choice, the root this panel's tree hangs below (owner 2026-11-29 08:19):
   * the Drilldown's region and activity limit each other, so the activity crumbs start at the
   * chosen region and the region crumbs at the chosen activity. Its X lifts it here, without
   * scrolling to the other panel.
   */
  readonly within?: {
    readonly kind: "region" | "activity";
    readonly point: DrillDownPoint | null;
    readonly onClear: () => void;
  };
}

/** A crumb's text wraps inside the crumb, so a long name takes lines rather than the row's width. */
const CRUMB = "h-auto min-h-8 max-w-full whitespace-normal py-1 text-left";

export const BreadCrumb = ({
  points,
  selected = null,
  onSelect,
  topLevelText = "Show All",
  within,
}: BreadCrumbProps) => {
  const root = within?.point ?? null;
  return (
    <div className="flex flex-wrap items-center gap-y-1" data-drilldown-breadcrumb="">
      {root && within && (
        <div className="flex items-center gap-2" data-drilldown-within={within.kind}>
          <span className="flex max-w-full items-start gap-1 rounded border border-gray-300 bg-white py-0.5 pl-1.5 pr-0.5 text-sm font-medium">
            <span className="whitespace-normal">
              {root.path} - {root.name}
            </span>
            <button
              type="button"
              className="rounded p-0.5 text-gray-500 hover:bg-gray-200 hover:text-gray-900"
              title={`Show every ${within.kind}`}
              aria-label={`Show every ${within.kind}`}
              onClick={within.onClear}
            >
              <X className="h-3.5 w-3.5" />
            </button>
          </span>
          <ArrowRight size={18} className="shrink-0" />
        </div>
      )}
      <Button
        size="sm"
        variant="ghost"
        className={`${CRUMB} ${!selected ? "underline" : ""}`}
        onClick={() => onSelect(null)}
      >
        {topLevelText}
      </Button>
      {points?.map((point) => (
        <div className="flex min-w-0 items-center space-x-2" key={point.path}>
          <ArrowRight size={18} className="shrink-0" />
          <Button
            size="sm"
            variant="ghost"
            className={`${CRUMB} ${point.path === selected?.path ? "underline" : ""}`}
            onClick={() => onSelect(point)}
          >
            {`${point.path} - ${point.name}`}
          </Button>
        </div>
      ))}
    </div>
  );
};
