"use client";

import Link from "next/link";
import type { LucideIcon } from "lucide-react";

/** One view of a view toggle: its name, its icon, and how to get to it. */
export interface ViewOption<V extends string> {
  view: V;
  label: string;
  Icon: LucideIcon;
  /** Where the view lives, when it is its own address (Search's list and map). */
  href?: string;
  /** What showing it means, for the title. */
  title?: string;
}

/**
 * Two or more views of the same thing, side by side with the one shown marked dark (em68v2, owner
 * 2026-11-29 08:52): a lone button naming the other view can read as a label for the one shown;
 * a toggle showing both cannot. One look for every view switch in the app (Search's List | Map,
 * Reports → Map's Map | Top Units). A view with an address is a link, so Back steps between views;
 * otherwise `onSelect` changes it.
 */
export function ViewToggle<V extends string>({
  options,
  current,
  onSelect,
  label,
  dataName,
}: {
  options: readonly ViewOption<V>[];
  current: V;
  onSelect?: (view: V) => void;
  /** What the views are views of, for screen readers: "Show the units as". */
  label: string;
  /** The data attribute naming this toggle in tests, e.g. "search-view". */
  dataName: string;
}) {
  const look = (active: boolean) =>
    `flex items-center gap-1.5 rounded px-3 py-1.5 text-sm font-medium ${active ? "bg-gray-900 text-white" : "text-gray-600 hover:bg-gray-100"}`;
  return (
    <div className="flex rounded-md border bg-white p-0.5" role="group" aria-label={label} {...{ [`data-${dataName}`]: "" }}>
      {options.map(({ view, label: name, Icon, href, title }) => {
        const active = view === current;
        const marks = { [`data-${dataName}-option`]: view, "aria-current": active ? ("page" as const) : undefined };
        const content = (
          <>
            <Icon className="h-4 w-4" />
            {name}
          </>
        );
        return href && !active ? (
          <Link key={view} href={href} className={look(false)} title={title} {...marks}>
            {content}
          </Link>
        ) : (
          <button
            key={view}
            type="button"
            aria-pressed={active}
            className={look(active)}
            title={title}
            onClick={() => !active && onSelect?.(view)}
            {...marks}
          >
            {content}
          </button>
        );
      })}
    </div>
  );
}
