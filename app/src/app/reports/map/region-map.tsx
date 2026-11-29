"use client";

// Reports → Map's map view (ppvxg2, owner 2026-11-28 21:07): the regions of the selection, as
// circles at each region's coordinates sized by the variable, beside a table of the figures. It
// reads nothing of its own for the figures: they come from statistical_unit_facet_drilldown under
// the page's filters, the one canonical sum. Only the region coordinates are read here.
import { useCallback, useMemo, useRef, useState, type ReactNode } from "react";
import { useAtomValue } from "jotai";
import useSWR from "swr";
import { ArrowDown, ArrowUp, Eye, X } from "lucide-react";
import type { GeoJSONSource, Map as MapLibreMap, MapLayerMouseEvent } from "maplibre-gl";
import { restClientAtom } from "@/atoms/rest-client";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { UnitMap, cssColour } from "@/components/map/unit-map";
import { BASEMAP_FONT, BASEMAP_FONT_BOLD } from "@/components/map/basemap";
import { featureBounds } from "@/components/map/map-data";
import { SpiderLegs } from "@/components/map/spider-legs";
import { ViewControl } from "@/components/map/view-control";
import { MapEmptyNote, MapPanelSkeleton } from "@/components/map/map-panel-states";
import type { DrillDownPoint } from "@/app/reports/types/drill-down";
import { reportingOf, valueOf, type Figures, type Measure } from "@/app/reports/drilldown/measures";
import type { TopOrder } from "./map-url";

interface MapRegion {
  path: string;
  code: string | null;
  name: string;
  latitude: number | null;
  longitude: number | null;
}

const parentOf = (p: string) => p.split(".").slice(0, -1).join(".");
/** The country ("") and every region from the top down to `p`: 46.01 gives "", 46, 46.01. */
const pathsUpTo = (p: string) => ["", ...p.split(".").filter(Boolean).map((_, i, parts) => parts.slice(0, i + 1).join("."))];
const whole = (x: number) => Math.round(x).toLocaleString("en");
/**
 * The pills' colours after the primary's, which is the unit type's own (as its circle): two greys
 * dark enough for white text, told apart by the dot each column heading carries.
 */
const OTHER_LEG_COLOURS = ["#334155", "#64748b"] as const;
/** A measure's pill colour: the primary in the unit type's colour, the others in OTHER_LEG_COLOURS. */
const legColour = (i: number, unitType: UnitType, read: (cssVariable: string) => string = cssColour) =>
  i === 0 ? read(`--color-${unitType}-500`) : (OTHER_LEG_COLOURS[i - 1] ?? OTHER_LEG_COLOURS[1]);
const oneDecimal = (x: number) => x.toLocaleString("en", { maximumFractionDigits: 1 });

export function RegionMap({
  points,
  selection,
  trail,
  region,
  onSelect,
  measures,
  unitType,
  frameName,
  isLoading,
  order,
  onOrderChange,
  leaf,
}: {
  /** The selection's parts with their figures, the bars' own points. */
  readonly points: DrillDownPoint[] | null | undefined;
  /** The selection's own figures, as the Drilldown's answer gives them. */
  readonly selection: Figures | null | undefined;
  /** The regions from the top down to the selection, the bars' breadcrumb. */
  readonly trail: DrillDownPoint[] | null | undefined;
  readonly region: DrillDownPoint | null;
  readonly onSelect: (p: DrillDownPoint | null) => void;
  /** The measures shown as columns, the primary first: it sizes the circles and orders the rows. */
  readonly measures: readonly Measure[];
  readonly unitType: UnitType;
  readonly frameName: string | null;
  readonly isLoading: boolean;
  /** Which end of the primary the rows start from, the same choice as the top units' (map-url). */
  readonly order: TopOrder;
  readonly onOrderChange: (order: TopOrder) => void;
  /** Rows the table shows under a region with no regions below it: its units (region-units). */
  readonly leaf?: ReactNode;
}) {
  const client = useAtomValue(restClientAtom);
  const at = region?.path ?? "";
  const primary = measures[0];
  // The part the eye rings on the map: it shows where a region lies without zooming to it, and
  // belongs to the map alone (owner 2026-11-28 15:38: it does not carry over to the bars).
  const [ringed, setRinged] = useState<string | null>(null);
  const mapRef = useRef<MapLibreMap | null>(null);
  const [mapReady, setMapReady] = useState(false);
  // The map as state for what draws over it (SpiderLegs); the ref serves effects and handlers.
  const [readyMap, setReadyMap] = useState<MapLibreMap | null>(null);

  const { data: countryName } = useSWR(client ? ["drilldown-map:country"] : null, async () => {
    const { data, error } = await client!.from("settings").select("country(name)").limit(1).single();
    if (error) throw error;
    return (data.country as { name: string } | null)?.name ?? null;
  });
  const { data: regions } = useSWR(client ? ["drilldown-map:regions"] : null, async () => {
    const { data, error } = await client!.from("region").select("path,code,name,latitude,longitude").order("path");
    if (error) throw error;
    return (data ?? []) as MapRegion[];
  });
  const byPath = useMemo(() => new Map((regions ?? []).map((r) => [r.path, r])), [regions]);
  const hasChildren = useMemo(() => new Set((regions ?? []).map((r) => parentOf(r.path))), [regions]);
  const isLeaf = at !== "" && regions !== undefined && !hasChildren.has(at);
  const nameOf = useCallback(
    (p: string) => (p ? (byPath.get(p)?.name ?? p) : (countryName ?? "Country")),
    [byPath, countryName]
  );

  // The parts of this selection only: while the next level is read the answer before it is kept.
  const parts = useMemo(
    () =>
      isLeaf
        ? []
        : [...(points ?? [])]
            .filter((p) => parentOf(p.path) === at)
            .sort((a, b) => (order === "desc" ? 1 : -1) * (valueOf(b, primary.key) - valueOf(a, primary.key))),
    [points, isLeaf, at, primary, order]
  );
  const go = useCallback(
    (p: DrillDownPoint | null) => {
      setRinged(null);
      onSelect(p);
    },
    [onSelect]
  );
  const goPath = useCallback(
    (path: string) => {
      if (!path) return go(null);
      const known = parts.find((p) => p.path === path) ?? trail?.find((p) => p.path === path);
      const r = byPath.get(path);
      go(known ?? ({ path, name: r?.name ?? path, code: r?.code ?? "", label: r?.code ?? "" } as DrillDownPoint));
    },
    [go, parts, trail, byPath]
  );

  const features = useMemo<GeoJSON.FeatureCollection<GeoJSON.Point>>(() => {
    const placed = isLeaf
      ? [{ path: at, total: 1, label: "" }]
      : parts.map((r) => ({ path: r.path, total: valueOf(r, primary.key), label: whole(valueOf(r, primary.key)) }));
    return {
      type: "FeatureCollection",
      features: placed.flatMap((p) => {
        const g = byPath.get(p.path);
        if (g?.latitude == null || g.longitude == null) return [];
        return [
          {
            type: "Feature" as const,
            geometry: { type: "Point" as const, coordinates: [Number(g.longitude), Number(g.latitude)] },
            properties: { path: p.path, name: g.name, total: p.total, figures: p.label },
          },
        ];
      }),
    };
  }, [parts, primary, byPath, isLeaf, at]);

  // Frames every circle of the level.
  const featuresRef = useRef(features);
  const fitRef = useRef(() => {});
  useGuardedEffect(
    () => {
      featuresRef.current = features;
      fitRef.current = () => {
        const map = mapRef.current;
        const b = featureBounds(featuresRef.current.features as never);
        if (!map || !b) return;
        const [w, s, e, n] = b;
        if (e - w < 0.01 && n - s < 0.01) map.easeTo({ center: [w, s], zoom: 9 });
        else map.fitBounds(b, { padding: 60, maxZoom: 10 });
      };
    },
    [features],
    "RegionMap:fit"
  );

  const onReady = useCallback((map: MapLibreMap) => {
    mapRef.current = map;
    map.doubleClickZoom.disable();
    map.addSource("regions", { type: "geojson", data: { type: "FeatureCollection", features: [] } });
    map.addSource("ringed", { type: "geojson", data: { type: "FeatureCollection", features: [] } });
    map.addLayer({
      id: "region-circles",
      type: "circle",
      source: "regions",
      layout: { "circle-sort-key": ["-", 0, ["get", "total"]] },
      paint: {
        "circle-color": cssColour("--color-enterprise-500"),
        "circle-opacity": 0.75,
        "circle-stroke-color": "#ffffff",
        "circle-stroke-width": 1.5,
        "circle-radius": 6,
      },
    });
    map.addLayer({
      id: "ringed-ring",
      type: "circle",
      source: "ringed",
      paint: { "circle-color": "rgba(0,0,0,0)", "circle-radius": 10, "circle-stroke-color": "#111827", "circle-stroke-width": 3 },
    });
    map.addLayer({
      id: "region-labels",
      type: "symbol",
      source: "regions",
      layout: {
        "text-field": ["format", ["get", "name"], { "text-font": ["literal", BASEMAP_FONT_BOLD] }, "\n", {}, ["get", "figures"], {}],
        "text-font": BASEMAP_FONT,
        "text-size": 13,
        "text-variable-anchor": ["top", "right"],
        "text-radial-offset": 1.2,
        "symbol-sort-key": ["-", 0, ["get", "total"]],
      },
      paint: { "text-color": "#111827", "text-halo-color": "#ffffff", "text-halo-width": 2.5 },
    });
    map.on("mouseenter", "region-circles", () => (map.getCanvas().style.cursor = "pointer"));
    map.on("mouseleave", "region-circles", () => (map.getCanvas().style.cursor = ""));
    // Fits the view to every circle shown, as the Regions map's button does.
    map.addControl(
      new ViewControl([{ title: "Show all the regions here", icon: "⤢", onClick: () => fitRef.current() }]),
      "top-left"
    );
    setMapReady(true);
    setReadyMap(map);
  }, []);

  // The map follows its box, not only the window: the page widens when the map is flipped in
  // and narrows on the way back, after the map has been drawn.
  const boxRef = useRef<HTMLDivElement>(null);
  useGuardedEffect(
    () => {
      const box = boxRef.current;
      if (!box || !mapReady) return;
      const observer = new ResizeObserver(() => mapRef.current?.resize());
      observer.observe(box);
      return () => observer.disconnect();
    },
    [mapReady],
    "RegionMap:resize"
  );

  // As on the search map: a click on a circle rings it and marks its row; a double click goes in.
  const handlers = useRef({ ring: setRinged, goPath });
  useGuardedEffect(
    () => {
      handlers.current = { ring: setRinged, goPath };
    },
    [goPath],
    "RegionMap:handlers"
  );
  useGuardedEffect(
    () => {
      const map = mapRef.current;
      if (!map || !mapReady) return;
      const onClick = (e: MapLayerMouseEvent) => {
        const f = map.queryRenderedFeatures(e.point, { layers: ["region-circles"] })[0];
        handlers.current.ring((f?.properties?.path as string | undefined) ?? null);
      };
      const onDouble = (e: MapLayerMouseEvent) => {
        const path = e.features?.[0]?.properties?.path as string | undefined;
        if (path) handlers.current.goPath(path);
      };
      map.on("click", onClick);
      map.on("dblclick", "region-circles", onDouble);
      return () => {
        map.off("click", onClick);
        map.off("dblclick", "region-circles", onDouble);
      };
    },
    [mapReady],
    "RegionMap:clicks"
  );

  const framed = useRef<string | null>(null);
  useGuardedEffect(
    () => {
      const map = mapRef.current;
      if (!map || !mapReady) return;
      (map.getSource("regions") as GeoJSONSource | undefined)?.setData(features);
      (map.getSource("ringed") as GeoJSONSource | undefined)?.setData({
        type: "FeatureCollection",
        features: features.features.filter((f) => f.properties?.path === ringed),
      });
      map.setPaintProperty("region-circles", "circle-color", cssColour(`--color-${unitType}-500`));
      const max = Math.max(1, ...features.features.map((f) => Number(f.properties?.total ?? 0)));
      map.setPaintProperty("region-circles", "circle-radius", ["interpolate", ["linear"], ["sqrt", ["max", 0, ["get", "total"]]], 0, 4, Math.sqrt(max), 28]);
      map.setLayoutProperty("region-labels", "text-radial-offset", ["interpolate", ["linear"], ["sqrt", ["max", 0, ["get", "total"]]], 0, 8 / 13, Math.sqrt(max), 32 / 13]);
      map.setLayoutProperty("region-labels", "visibility", isLeaf ? "none" : "visible");
      // Frames a new level once its own parts are drawn.
      if (features.features.length > 0 && framed.current !== at) {
        framed.current = at;
        fitRef.current();
      }
    },
    [features, mapReady, unitType, at, ringed, isLeaf],
    "RegionMap:draw"
  );

  // A figure; a variable's tooltip gives its mean over the units that report it. Shares are read
  // from the bars, whose lengths show them better than a percentage (owner 2026-11-28 14:46).
  const cell = (m: Measure, f: Figures) => {
    const value = valueOf(f, m.key);
    const n = reportingOf(f, m.key);
    return (
      <td
        key={m.key}
        className={`py-1 pl-3 text-right tabular-nums ${m.key === primary.key ? "font-medium" : ""}`}
        title={n !== undefined ? (n > 0 ? `mean ${oneDecimal(value / n)} over the ${whole(n)} of ${whole(f.count)} that report it` : "no unit reports it") : undefined}
      >
        {whole(value)}
      </td>
    );
  };
  const parentPath = parentOf(at);

  return (
    // Side by side from md up: a square map, as tall as the window allows, and the table beside
    // it in the rest, at its full height, so the page scrolls rather than a box inside it; the
    // map stays in view. On a narrow screen the map sits above the table.
    <div className="flex flex-col rounded border bg-white md:flex-row md:items-start" data-drilldown-region-map="">
      <div
        ref={boxRef}
        className="relative h-[50vh] min-w-0 md:sticky md:top-0 md:aspect-square md:h-auto md:w-[min(75vh,60%)] md:shrink-0"
      >
        <UnitMap onReady={onReady} className="absolute inset-0" />
        {/* Each shown measure as a leg to a pill, as Search's map shows each unit type (owner
            2026-11-29 09:34): the primary sizes the circle and is its first pill, in the circle's
            colour; the others are grey, matched by the dot on their column's heading. */}
        {readyMap && measures.length > 1 && (
          <SpiderLegs
            map={readyMap}
            points={features.features.flatMap((f) => {
              // At the lowest level the one circle is the selection itself, so its legs carry the
              // selection's own figures (owner 2026-11-29 10:31, Kongsvinger).
              const part: Figures | undefined = isLeaf ? (selection ?? undefined) : parts.find((p) => p.path === f.properties?.path);
              if (!part) return [];
              return [
                {
                  path: String(f.properties?.path ?? at),
                  name: String(f.properties?.name ?? nameOf(at)),
                  total: isLeaf ? 1 : valueOf(part, primary.key),
                  coordinates: f.geometry.coordinates as [number, number],
                  values: Object.fromEntries(measures.map((m) => [m.key, valueOf(part, m.key)])),
                },
              ];
            })}
            legs={measures.map((m, i) => ({
              key: m.key,
              colour: legColour(i, unitType),
              name: m.key === "count" ? "units" : m.label.toLowerCase(),
            }))}
            focus={ringed}
            radius={(total) => {
              const max = Math.max(1, ...parts.map((p) => valueOf(p, primary.key)));
              return 4 + (Math.sqrt(Math.max(0, total)) / Math.sqrt(max)) * 24;
            }}
            onPick={(p) => setRinged(p.path)}
          />
        )}
      </div>
      <div className="min-w-0 flex-1 space-y-3 self-stretch overflow-x-auto border-t p-3 text-sm md:min-w-[24rem] md:border-l md:border-t-0">
        {/* The way up (owner 2026-11-29 08:38): every level above the selection is a link, as on
            the search's map, so any level is one click away; the X clears the region filter. */}
        <nav aria-label="Region trail" className="flex flex-wrap items-center gap-1" data-reports-map-trail="">
          {pathsUpTo(at).map((p, i, all) => (
            <span key={p || "country"} className="flex items-center gap-1">
              {i > 0 && <span className="text-gray-400">›</span>}
              {i === all.length - 1 ? (
                <span className="font-medium" aria-current="location">
                  {nameOf(p)}
                </span>
              ) : (
                <button type="button" className="underline-offset-2 hover:underline" onClick={() => goPath(p)}>
                  {nameOf(p)}
                </button>
              )}
            </span>
          ))}
          {at && (
            <button
              type="button"
              className="ml-1 rounded p-0.5 text-gray-400 hover:bg-gray-100 hover:text-gray-900"
              title={`Show all of ${nameOf("")}`}
              aria-label="Clear the region"
              onClick={() => goPath("")}
              data-reports-map-trail-clear=""
            >
              <X className="h-3.5 w-3.5" />
            </button>
          )}
        </nav>
        {selection && selection.count === 0 && !isLeaf && <MapEmptyNote frameName={frameName} />}
        {/* One table: the selection's own row on top, framed, then its parts, largest first by
            the primary. Comparing regions is reading down a column. */}
        <table className="w-full border-collapse" data-drilldown-map-table="">
          <thead>
            <tr className="text-xs text-gray-500">
              <th className="pb-1 text-left font-medium uppercase tracking-wide">
                {at ? "Selected region" : "Selected country"}
              </th>
              {measures.map((m, i) => (
                <th key={m.key} className={`whitespace-nowrap pb-1 pl-3 text-right font-medium ${m.key === primary.key ? "text-gray-900" : ""}`}>
                  {measures.length > 1 && (
                    <span
                      className="mr-1 inline-block h-2 w-2 rounded-full align-middle"
                      style={{ backgroundColor: legColour(i, unitType, (v) => `var(${v})`) }}
                      aria-hidden
                      data-measure-dot={m.key}
                    />
                  )}
                  {m.label}
                </th>
              ))}
              <th className="w-8" />
            </tr>
          </thead>
          <tbody>
            <tr className="border-2 border-gray-900 bg-gray-50" data-drilldown-map-selection="">
              <td className="py-1.5 pl-2 font-medium">
                {nameOf(at)}
                {at && <span className="ml-1.5 text-xs font-normal text-gray-500">{byPath.get(at)?.code ?? at}</span>}
              </td>
              {selection
                ? measures.map((m) => cell(m, selection))
                : measures.map((m) => (
                    <td key={m.key} className="py-1.5 pl-3 text-right text-xs text-gray-500">
                      {isLoading ? "…" : ""}
                    </td>
                  ))}
              <td className="pr-1 text-right">
                {at && (
                  <span className="flex items-center justify-end">
                    <button
                      type="button"
                      className="rounded p-1 text-gray-500 hover:bg-gray-200 hover:text-gray-900"
                      title={`Back to ${nameOf(parentPath)}`}
                      aria-label={`Back to ${nameOf(parentPath)}`}
                      onClick={() => goPath(parentPath)}
                    >
                      <X className="h-4 w-4" />
                    </button>
                  </span>
                )}
              </td>
            </tr>
            {!isLeaf && parts.length > 0 && (
              <tr>
                <td colSpan={measures.length + 2} className="pt-3 pb-1">
                  {/* Says what the rows are and turns their order, as the top units' heading does
                      (owner 2026-11-29 09:28): one look for "sorted by, click to turn". */}
                  <button
                    type="button"
                    className="flex items-center gap-1.5 rounded text-sm font-medium text-gray-900 hover:text-gray-600"
                    title={order === "desc" ? "Show the smallest first" : "Show the largest first"}
                    onClick={() => onOrderChange(order === "desc" ? "asc" : "desc")}
                    data-reports-map-region-order={order}
                  >
                    The {parts.length} {at ? (parts.length === 1 ? "subregion" : "subregions") : parts.length === 1 ? "region" : "regions"} by{" "}
                    {primary.label.toLowerCase()}, {order === "desc" ? "largest" : "smallest"} first
                    {order === "desc" ? <ArrowDown className="h-4 w-4" /> : <ArrowUp className="h-4 w-4" />}
                  </button>
                </td>
              </tr>
            )}
            {/* As on the search map and the Regions map: a row click goes in, so it becomes the
                selection, down to the lowest level; the units of any selection open from the
                page's one "Statistical Units" button, so rows carry no links of their own (owner
                2026-11-28 15:38). The eye only rings the region's circle on the map. */}
            {parts.map((r) => (
              <tr
                key={r.path}
                className={`cursor-pointer ${r.path === ringed ? "bg-gray-100" : "hover:bg-gray-50"}`}
                onClick={() => go(r)}
                title={`Go into ${r.name}`}
                data-drilldown-map-row={r.path}
              >
                <td className="max-w-[16rem] truncate py-1 pl-2">{r.name}</td>
                {measures.map((m) => cell(m, r))}
                <td className="pr-1 text-right" onClick={(e) => e.stopPropagation()}>
                  <span className="flex items-center justify-end">
                    <button
                      type="button"
                      className={`rounded p-1 hover:bg-gray-200 hover:text-gray-900 ${r.path === ringed ? "text-gray-900" : "text-gray-400"}`}
                      title={r.path === ringed ? `Stop showing where ${r.name} is` : `Show where ${r.name} is`}
                      aria-pressed={r.path === ringed}
                      onClick={() => setRinged(r.path === ringed ? null : r.path)}
                    >
                      <Eye className="h-4 w-4" />
                    </button>
                  </span>
                </td>
              </tr>
            ))}
            {isLeaf && leaf}
          </tbody>
        </table>
        {!isLeaf && parts.length === 0 && isLoading && <MapPanelSkeleton rows={8} />}
      </div>
    </div>
  );
}
