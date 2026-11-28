"use client";

import { ReactNode, useRef } from "react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { cn } from "@/lib/utils";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";

const reportLinks = [
  { href: "/reports", label: "Units Over Time" },

  {
    href: "/reports/history-changes",
    label: "Changes Over Time",
  },
  { href: "/reports/drilldown", label: "Drilldown" },
  { href: "/reports/statistical-variables", label: "Variables Over Time" },
  { href: "/reports/map", label: "Map" },
];

export default function ReportsLayout({
  children,
}: {
  readonly children: ReactNode;
}) {
  const pathname = usePathname();
  // The folded row scrolls sideways; the current report's link is brought into it, so the reader
  // sees where they are and that the row scrolls (rabbit's review of 59va8w).
  const activeFoldedLink = useRef<HTMLAnchorElement>(null);
  useGuardedEffect(
    () => {
      activeFoldedLink.current?.scrollIntoView({ inline: "nearest", block: "nearest" });
    },
    [pathname],
    "ReportsLayout:activeFoldedLinkIntoView"
  );

  return (
    // clip, not hidden: hidden makes main a scroll box of its own, so a sticky map inside a
    // report would stick to main instead of staying in the window's view. Below md the side menu
    // folds into a row of links above the report, so the report gets the screen's width (59va8w).
    // min-w-0: the body is a grid whose column otherwise grows to the widest report content.
    <main className="flex w-full min-w-0 flex-col overflow-x-clip md:flex-row">
      <nav
        className="flex gap-1 overflow-x-auto border-b border-gray-200 bg-gray-50 px-2 py-2 md:hidden"
        aria-label="Reports"
        data-reports-menu-folded=""
      >
        {reportLinks.map((link) => {
          const isActive = pathname === link.href;
          return (
            <Link
              key={link.href}
              href={link.href}
              ref={isActive ? activeFoldedLink : undefined}
              aria-current={isActive ? "page" : undefined}
              className={cn(
                "shrink-0 whitespace-nowrap rounded-md px-2 py-1.5 text-sm transition",
                isActive ? "bg-gray-200 font-semibold text-gray-900" : "text-gray-600 hover:bg-gray-100 hover:text-gray-900"
              )}
            >
              {link.label}
            </Link>
          );
        })}
      </nav>
      <aside className="hidden min-w-56 flex-col border-r border-gray-200 bg-gray-50 md:flex">
        <div className="p-6 border-b border-gray-200">
          <h2 className="text-sm font-semibold uppercase tracking-wide text-gray-500">
            Reports
          </h2>
        </div>
        <nav className="p-4 flex flex-col space-y-2">
          {reportLinks.map((link) => {
            const isActive = pathname === link.href;
            return (
              <Link
                key={link.href}
                href={link.href}
                className={cn(
                  "rounded-md px-2 py-1.5 text-sm transition flex items-center gap-2",
                  isActive
                    ? "bg-gray-100 text-gray-900 font-semibold"
                    : "text-gray-600 hover:text-gray-900 hover:bg-gray-50"
                )}
              >
                {link.label}
              </Link>
            );
          })}
        </nav>
      </aside>

      {/* Reports → Map sets its own width: a square map beside its table needs the window's. */}
      <section
        className={cn(
          "mx-auto w-full flex-1 min-w-0 p-3 md:p-8 md:py-12",
          pathname === "/reports/map" ? "max-w-screen-2xl" : "max-w-5xl"
        )}
      >
        {children}
      </section>
    </main>
  );
}
