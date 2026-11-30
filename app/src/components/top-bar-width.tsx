import type { ReactNode } from "react";
import { cn } from "@/lib/utils";

/**
 * The top bar's own box: centred, as wide as the navbar's (max-w-(--breakpoint-xl)) with its
 * padding (components/navbar.tsx). Content placed at this box's right edge stands directly under
 * the menu (☰), whatever width the page's own content has; a view toggle goes there on every page
 * (em68v2, owner 2026-11-29 18:45-18:49). Change the two together.
 */
export function TopBarWidth({ children, className }: { children: ReactNode; className?: string }) {
  return <div className={cn("mx-auto w-full max-w-(--breakpoint-xl) px-2 lg:px-4", className)}>{children}</div>;
}
