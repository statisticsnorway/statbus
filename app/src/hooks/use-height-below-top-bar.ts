"use client";

import { useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";

/**
 * The window's height below the top bar, in pixels: the room a full-height view (the search's map,
 * b2wwd3) has once the page is scrolled to it. The top bar is the page's first header
 * ([data-top-bar]); its height is measured, not assumed, as it wraps on narrow screens. Null
 * until measured in the browser, so the server render leaves the height to CSS.
 */
export function useHeightBelowTopBar(): number | null {
  const [height, setHeight] = useState<number | null>(null);
  useGuardedEffect(
    () => {
      // The bar is looked up on every measure: it mounts after the page (the navbar's Suspense) and
      // changes from its skeleton to the signed-in bar, each a change of the body's size.
      const measure = () => {
        const bar = document.querySelector("[data-top-bar]");
        setHeight(Math.round(window.innerHeight - (bar?.getBoundingClientRect().height ?? 0)));
      };
      measure();
      const observer = new ResizeObserver(measure);
      observer.observe(document.body);
      window.addEventListener("resize", measure);
      return () => {
        observer.disconnect();
        window.removeEventListener("resize", measure);
      };
    },
    [],
    "useHeightBelowTopBar:measure"
  );
  return height;
}
