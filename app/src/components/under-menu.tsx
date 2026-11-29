"use client";

import { useState, type ReactNode } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";

/**
 * A view toggle directly under the menu (☰), for a page whose header sits in a column that is not
 * the top bar's box (Reports pages, to the right of the Reports menu), where TopBarWidth cannot
 * line it up (em68v2, owner 2026-11-29 18:49). It sits at the right of its box and is shifted by
 * the distance between that box's right edge and the menu button's, measured on every resize.
 * Without the button (signed out) it stays at the box's right.
 */
export function UnderMenu({ children }: { children: ReactNode }) {
  const [box, setBox] = useState<HTMLDivElement | null>(null);
  const [shift, setShift] = useState(0);
  useGuardedEffect(
    () => {
      const parent = box?.parentElement;
      if (!parent) return;
      const place = () => {
        const menu = document.querySelector("[data-menu-button]");
        setShift(menu ? Math.round(parent.getBoundingClientRect().right - menu.getBoundingClientRect().right) : 0);
      };
      place();
      const observer = new ResizeObserver(place);
      observer.observe(document.documentElement);
      observer.observe(parent);
      return () => observer.disconnect();
    },
    [box],
    "UnderMenu:place"
  );
  return (
    <div ref={setBox} className="absolute" style={{ right: shift }} data-under-menu="">
      {children}
    </div>
  );
}
