"use client";

import { useRef, useState } from "react";
import type { Map as MapLibreMap } from "maplibre-gl";
import "maplibre-gl/dist/maplibre-gl.css";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { BASEMAP_BORDER_LAYERS, BASEMAP_STYLE_URL } from "./basemap";

/**
 * A MapLibre map on the StatBus base map, for any of the map pages (z2qt08). MapLibre is
 * loaded on first use only (about 220 KB gzip), as the reports load Highcharts. `onReady`
 * runs once the style has loaded, with the map, to add the page's sources and layers; the
 * page keeps the map to update its data.
 */
export function UnitMap({
  onReady,
  className,
  initialBounds,
  cooperative = true,
}: {
  onReady: (map: MapLibreMap) => void;
  className?: string;
  initialBounds?: [number, number, number, number] | null;
  /**
   * Whether the map shares its gestures with a page that scrolls (owner 2026-11-30 01:22, b2wwd3):
   * a plain wheel or one finger scrolls the page, and the map zooms with Ctrl (⌘ on a Mac) and
   * the wheel and pans with two fingers, saying so the first time (MapLibre's cooperative
   * gestures). Off for a map that fills the screen with nothing else to scroll (the expanded
   * unit map), where the plain wheel zooms.
   */
  cooperative?: boolean;
}) {
  const containerRef = useRef<HTMLDivElement>(null);
  const [error, setError] = useState<string | null>(null);
  // Read once at mount: the page's later changes go through the map it got in onReady.
  const onReadyRef = useRef(onReady);
  const boundsRef = useRef(initialBounds);
  // Read at mount; a later change is applied to the map below.
  const cooperativeRef = useRef(cooperative);
  const mapRef = useRef<MapLibreMap | null>(null);
  useGuardedEffect(
    () => {
      const gestures = mapRef.current?.cooperativeGestures;
      if (!gestures) return;
      if (cooperative) gestures.enable();
      else gestures.disable();
    },
    [cooperative],
    "UnitMap:cooperative"
  );

  useGuardedEffect(
    () => {
      let map: MapLibreMap | null = null;
      let cancelled = false;
      import("maplibre-gl")
        .then(
          ({ Map, NavigationControl, AttributionControl, setWorkerUrl }) => {
            if (cancelled || !containerRef.current) return;
            // MapLibre finds its worker next to its own module (import.meta.url), which after
            // bundling is a Next chunk, not maplibre-gl/dist; the bundler emits the worker as an
            // asset at this URL instead.
            setWorkerUrl(
              new URL(
                "maplibre-gl/dist/maplibre-gl-worker.mjs",
                import.meta.url
              ).href
            );
            const bounds = boundsRef.current;
            map = new Map({
              container: containerRef.current,
              style: BASEMAP_STYLE_URL,
              ...(bounds
                ? { bounds, fitBoundsOptions: { padding: 40 } }
                : { center: [10, 62], zoom: 4 }),
              attributionControl: false,
              // The world once (team feedback 2026-11-26, z2qt08): no copies of it side by side,
              // and no zooming out past the whole of it.
              renderWorldCopies: false,
              minZoom: 1,
              cooperativeGestures: cooperativeRef.current,
              // The hint over a map in a scrolling page (owner 2026-11-30 05:21, 05:23): the key with
              // the wheel zooms where the mouse is. The + and − buttons zoom about the centre, so
              // the hint leaves them out.
              locale: {
                "CooperativeGesturesHandler.WindowsHelpText": "Ctrl + scroll zooms where the mouse is",
                "CooperativeGesturesHandler.MacHelpText": "⌘ + scroll zooms where the mouse is",
                "CooperativeGesturesHandler.MobileHelpText": "Use two fingers to move the map",
              },
            });
            mapRef.current = map;
            map.addControl(
              new NavigationControl({ showCompass: false }),
              "top-left"
            );
            map.addControl(
              new AttributionControl({ compact: true }),
              "bottom-right"
            );
            // The compact attribution opens itself on maps wider than 640 px, at load and on every
            // resize; it starts as the ⓘ on every map, opened by a click (owner 2026-11-24: it
            // covered the smaller unit map). A click on the ⓘ still toggles it.
            const collapseAttribution = () => {
              const attribution = containerRef.current?.querySelector(
                ".maplibregl-ctrl-attrib"
              );
              attribution?.classList.remove("maplibregl-compact-show");
              attribution?.removeAttribute("open");
            };
            map.once("load", collapseAttribution);
            map.on("resize", collapseAttribution);
            map.on("error", (e) =>
              setError(e.error?.message ?? "The map could not load.")
            );
            map.once("load", () => {
              if (cancelled || !map) return;
              // No borders on any StatBus map (BASEMAP_BORDER_LAYERS says why).
              for (const id of BASEMAP_BORDER_LAYERS)
                if (map.getLayer(id))
                  map.setLayoutProperty(id, "visibility", "none");
              // Development only: driven browser checks reach the map to project and move it.
              if (process.env.NODE_ENV === "development")
                (
                  window as unknown as { __statbusMap?: MapLibreMap }
                ).__statbusMap = map;
              onReadyRef.current(map);
            });
          }
        )
        .catch((e: unknown) =>
          setError(e instanceof Error ? e.message : String(e))
        );
      return () => {
        cancelled = true;
        map?.remove();
      };
    },
    [],
    "UnitMap:create"
  );

  return (
    <div className={className} data-unit-map="">
      <div ref={containerRef} className="h-full w-full" />
      {error && (
        <p
          className="absolute left-1/2 top-4 -translate-x-1/2 rounded bg-red-50 px-3 py-2 text-sm text-red-700 shadow"
          role="alert"
        >
          {error}
        </p>
      )}
    </div>
  );
}

/** A CSS variable's colour on this page (the unit-type colours of globals.css), for MapLibre paint. */
export function cssColour(variable: string): string {
  return getComputedStyle(document.documentElement)
    .getPropertyValue(variable)
    .trim();
}
