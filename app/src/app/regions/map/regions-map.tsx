"use client";

import { useCallback, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { Eye, Pencil, Search, X } from "lucide-react";
import { useAtomValue } from "jotai";
import useSWR from "swr";
import type {
  GeoJSONSource,
  Map as MapLibreMap,
  MapLayerMouseEvent,
} from "maplibre-gl";
import { restClientAtom } from "@/atoms/rest-client";
import { usePermission } from "@/atoms/auth";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { UnitMap, pointOf } from "@/components/map/unit-map";
import { BASEMAP_FONT } from "@/components/map/basemap";
import { ViewControl } from "@/components/map/view-control";
import { featureBounds } from "@/components/map/map-data";
import { RegionCentreDialog } from "../region-centre-dialog";
import { RegionsHeader } from "../regions-header";
import { TopBarWidth } from "@/components/top-bar-width";

/** A region as the map shows it: where it is, if it has a centre. */
interface MapRegion {
  id: number;
  path: string;
  code: string | null;
  name: string;
  latitude: number | null;
  longitude: number | null;
  altitude: number | null;
}

type DotProperties = { path: string; name: string };

/** The parent path of a region path: "46.4601" -> "46", "46" -> "" (the country). */
function parentOf(path: string): string {
  return path.split(".").slice(0, -1).join(".");
}

/** ?at= in the URL: a region path, or absent for the country's top level. */
function parseAt(at: string | null): string {
  return at && /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$/.test(at) ? at : "";
}

/**
 * The Regions map shows where the regions are, nothing else (owner 2026-11-26, z2qt08: the team
 * found it overlapped the search's map, which shows units by region). It opens on the country's
 * top regions; a region with regions below it can be entered, as the list's rows go down a level.
 * Every region with a centre is one dot of the same size, all of them framed, so a far-off region
 * (Svalbard) is in view; a region without a centre is listed under Not on the map, where an admin
 * places it. It reads only the region table, so it works before any unit is loaded.
 */
export function RegionsMap() {
  const client = useAtomValue(restClientAtom);
  const router = useRouter();
  const searchParams = useSearchParams();
  const requested = parseAt(searchParams?.get("at") ?? null);
  const { canAccessAdminTools } = usePermission();
  const [editing, setEditing] = useState<MapRegion | null>(null);
  const [picked, setPicked] = useState<string | null>(null);
  // Narrows both lists to the regions whose name or code contains the text; a long level (a
  // county's municipalities) is hard to scan otherwise (owner 2026-11-27, as on the earlier map).
  const [query, setQuery] = useState("");

  const { data: country } = useSWR(
    client ? ["regions-map:country"] : null,
    async () => {
      const { data, error } = await client!
        .from("settings")
        .select("country(name)")
        .limit(1)
        .single();
      if (error) throw error;
      return (data.country as { name: string } | null)?.name ?? null;
    }
  );
  const {
    data: regions,
    error: readError,
    mutate: reloadRegions,
  } = useSWR(client ? ["regions-map:regions"] : null, async () => {
    const { data, error } = await client!
      .from("region")
      .select("id,path,code,name,latitude,longitude,altitude")
      .order("path");
    if (error) throw error;
    return (data ?? []) as MapRegion[];
  });

  const byPath = useMemo(
    () => new Map((regions ?? []).map((r) => [r.path, r])),
    [regions]
  );
  const hasChildren = useMemo(
    () => new Set((regions ?? []).map((r) => parentOf(r.path))),
    [regions]
  );
  // A path the table does not have (an old or mistyped link) shows the top level.
  const at = requested && regions && !byPath.has(requested) ? "" : requested;
  const selected = at ? (byPath.get(at) ?? null) : null;
  // What the map shows: the selection's children, or a region with none below it as itself.
  const children = useMemo(
    () => (regions ?? []).filter((r) => parentOf(r.path) === at),
    [regions, at]
  );
  const shown = children.length === 0 && selected ? [selected] : children;
  const placed = shown.filter((r) => r.latitude != null && r.longitude != null);
  const unplaced = shown.filter(
    (r) => r.latitude == null || r.longitude == null
  );
  // The lists as the find field narrows them; the map keeps every dot of the level. The picked
  // region stays listed, so it can still be unpicked.
  const needle = query.trim().toLocaleLowerCase();
  const matches = (r: MapRegion) =>
    !needle ||
    r.path === picked ||
    r.name.toLocaleLowerCase().includes(needle) ||
    (r.code ?? r.path).toLocaleLowerCase().includes(needle);
  const shownPlaced = placed.filter(matches);
  const shownUnplaced = unplaced.filter(matches);
  // Matches anywhere in the region tree below or beside this level (owner 2026-11-27 21:34: the
  // find field reached only the level in view, so Haram was not found from Norway). Each shows
  // with the trail to it, and a click goes straight into it.
  const elsewhere = useMemo(() => {
    if (!needle || !regions) return [];
    const here = new Set(shown.map((r) => r.path));
    return regions
      .filter(
        (r) =>
          !here.has(r.path) &&
          (r.name.toLocaleLowerCase().includes(needle) ||
            (r.code ?? r.path).toLocaleLowerCase().includes(needle))
      )
      .slice(0, 50);
    // eslint-disable-next-line react-hooks/exhaustive-deps -- shown is derived from regions and at
  }, [needle, regions, at]);
  const trailOf = (path: string) =>
    [
      country ?? "Country",
      ...path
        .split(".")
        .slice(0, -1)
        .map((_, i, labels) => byPath.get(path.split(".").slice(0, i + 1).join("."))?.name ?? labels[i]),
    ].join(" › ");
  const features = useMemo<
    GeoJSON.FeatureCollection<GeoJSON.Point, DotProperties>
  >(
    () => ({
      type: "FeatureCollection",
      features: placed.map((r) => ({
        type: "Feature",
        geometry: {
          type: "Point",
          coordinates: [Number(r.longitude), Number(r.latitude)],
        },
        properties: { path: r.path, name: r.name },
      })),
    }),
    // eslint-disable-next-line react-hooks/exhaustive-deps -- placed is derived from shown each render
    [regions, at]
  );

  const go = useCallback(
    (path: string) => {
      setPicked(null);
      setQuery("");
      router.push(
        path ? `/regions/map?at=${encodeURIComponent(path)}` : "/regions/map",
        { scroll: false }
      );
    },
    [router]
  );

  const mapRef = useRef<MapLibreMap | null>(null);
  const [mapReady, setMapReady] = useState(false);
  const featuresRef = useRef(features);
  // Frames every dot, the far-off ones too (the team asked where Svalbard was); one dot is
  // centred at a fixed zoom.
  const fitAll = useCallback(() => {
    const map = mapRef.current;
    const bounds = featureBounds(featuresRef.current.features);
    if (!map || !bounds) return;
    const [west, south, east, north] = bounds;
    if (east - west < 0.01 && north - south < 0.01) {
      map.easeTo({ center: [west, south], zoom: 9 });
      return;
    }
    map.fitBounds(bounds, { padding: 60, maxZoom: 11 });
  }, []);
  const pickRef = useRef<(path: string | null) => void>(() => {});
  const goRef = useRef(go);

  const onReady = useCallback(
    (map: MapLibreMap) => {
      mapRef.current = map;
      map.addSource("regions", {
        type: "geojson",
        data: { type: "FeatureCollection", features: [] },
      });
      map.addSource("picked", {
        type: "geojson",
        data: { type: "FeatureCollection", features: [] },
      });
      map.addLayer({
        id: "region-dots",
        type: "circle",
        source: "regions",
        paint: {
          "circle-color": "#334155",
          "circle-radius": 6,
          "circle-stroke-color": "#ffffff",
          "circle-stroke-width": 1.5,
        },
      });
      map.addLayer({
        id: "picked-ring",
        type: "circle",
        source: "picked",
        paint: {
          "circle-color": "rgba(0,0,0,0)",
          "circle-radius": 10,
          "circle-stroke-color": "#111827",
          "circle-stroke-width": 3,
        },
      });
      map.addLayer({
        id: "region-names",
        type: "symbol",
        source: "regions",
        layout: {
          "text-field": ["get", "name"],
          "text-font": BASEMAP_FONT,
          "text-size": 13,
          "text-variable-anchor": ["top", "bottom", "left", "right"],
          "text-radial-offset": 0.8,
          "text-justify": "auto",
        },
        paint: {
          "text-color": "#111827",
          "text-halo-color": "#ffffff",
          "text-halo-width": 2,
        },
      });
      map.addControl(
        new ViewControl([
          { title: "Show all the regions", icon: "⤢", onClick: () => fitAll(), fitsAll: true },
        ]),
        "top-left"
      );
      map.on(
        "mouseenter",
        "region-dots",
        () => (map.getCanvas().style.cursor = "pointer")
      );
      map.on(
        "mouseleave",
        "region-dots",
        () => (map.getCanvas().style.cursor = "")
      );
      // A click picks a region; a double click goes into it, as a row click does. A click on empty
      // map keeps the picked region (owner 2026-11-30 06:58); its eye unpicks it.
      map.on("click", (e) => {
        const f = map.queryRenderedFeatures(e.point, {
          layers: ["region-dots"],
        })[0];
        const path = f?.properties?.path as string | undefined;
        if (path !== undefined) pickRef.current(path);
      });
      map.on("dblclick", "region-dots", (e: MapLayerMouseEvent) => {
        const path = e.features?.[0]?.properties?.path as string | undefined;
        if (path === undefined) return;
        e.preventDefault();
        goRef.current(path);
      });
      setMapReady(true);
    },
    [fitAll]
  );

  const pick = useCallback((path: string | null) => {
    setPicked(path);
    const map = mapRef.current;
    const f = featuresRef.current.features.find(
      (x) => x.properties.path === path
    );
    (map?.getSource("picked") as GeoJSONSource | undefined)?.setData({
      type: "FeatureCollection",
      features: f ? [f] : [],
    });
    if (
      map &&
      f &&
      !map.getBounds().contains(f.geometry.coordinates as [number, number])
    ) {
      map.easeTo({ center: f.geometry.coordinates as [number, number] });
    }
  }, []);

  // The map's handlers read these when they run, so they are kept current after each render.
  useGuardedEffect(
    () => {
      pickRef.current = pick;
      goRef.current = go;
    },
    [pick, go],
    "RegionsMap:handlers"
  );

  // New dots: drawn, and a new level framed whole. A saved centre redraws without moving the view.
  const framedAt = useRef<string | null>(null);
  useGuardedEffect(
    () => {
      const map = mapRef.current;
      if (!map || !mapReady || !regions) return;
      featuresRef.current = features;
      (map.getSource("regions") as GeoJSONSource | undefined)?.setData(
        features
      );
      const ringed = features.features.filter(
        (f) => f.properties.path === picked
      );
      (map.getSource("picked") as GeoJSONSource | undefined)?.setData({
        type: "FeatureCollection",
        features: ringed,
      });
      if (framedAt.current !== at && features.features.length > 0) {
        framedAt.current = at;
        fitAll();
      }
    },
    [features, mapReady, regions, at, picked, fitAll],
    "RegionsMap:draw"
  );

  const countryName = country ?? "Country";
  const trail = (
    <nav
      aria-label="Region trail"
      className="flex flex-wrap items-center gap-1 text-sm"
      data-regions-map-trail=""
    >
      {[
        "",
        ...(at
          ? at
              .split(".")
              .map((_, i, labels) => labels.slice(0, i + 1).join("."))
          : []),
      ].map((p, i, all) => (
        <span key={p || "country"} className="flex items-center gap-1">
          {i > 0 && <span className="text-gray-400">›</span>}
          {i === all.length - 1 ? (
            <span className="font-medium" aria-current="location">
              {p ? (byPath.get(p)?.name ?? p) : countryName}
            </span>
          ) : (
            <button
              type="button"
              className="underline-offset-2 hover:underline"
              onClick={() => go(p)}
            >
              {p ? (byPath.get(p)?.name ?? p) : countryName}
            </button>
          )}
        </span>
      ))}
      {/* Back to the top at once, as on the search's map (owner 2026-11-27). */}
      {at && (
        <button
          type="button"
          className="ml-1 rounded p-0.5 text-gray-400 hover:bg-gray-100 hover:text-gray-900"
          title={`Back to ${countryName}`}
          aria-label={`Back to ${countryName}`}
          onClick={() => go("")}
          data-regions-map-trail-clear=""
        >
          <X className="h-3.5 w-3.5" />
        </button>
      )}
    </nav>
  );

  // Each row ends in two fixed-width icon columns, the pencil then the eye, kept even when empty
  // so the icons line up down both lists (owner 2026-11-27). A click on a row goes in where there
  // are regions below it; the eye shows where it is on the map without going in.
  const editButton = (r: MapRegion, label: string) => (
    <span className="flex w-7 shrink-0 justify-center">
      {canAccessAdminTools && (
        <button
          type="button"
          className="rounded p-1 text-gray-500 hover:bg-gray-200 hover:text-gray-900"
          onClick={() => setEditing(r)}
          title={label}
          aria-label={`${label}: ${r.name}`}
          data-regions-map-edit-centre={r.path}
        >
          <Pencil className="h-3.5 w-3.5" />
        </button>
      )}
    </span>
  );
  const showButton = (r: MapRegion) => (
    <span className="flex w-7 shrink-0 justify-center">
      {r.latitude != null && r.longitude != null && (
        <button
          type="button"
          className={`rounded p-1 hover:bg-gray-200 hover:text-gray-900 ${r.path === picked ? "text-gray-900" : "text-gray-400"}`}
          title={
            r.path === picked
              ? `Hide where ${r.name} is`
              : `Show where ${r.name} is`
          }
          aria-label={
            r.path === picked
              ? `Hide where ${r.name} is`
              : `Show where ${r.name} is`
          }
          aria-pressed={r.path === picked}
          onClick={() => pick(r.path === picked ? null : r.path)}
          data-child-show={r.path}
        >
          <Eye className="h-4 w-4" />
        </button>
      )}
    </span>
  );
  // A row's own click goes in, as on the other maps, so the region becomes the Selected one, with
  // its centre and pencil, whether or not it has regions below it (owner 2026-11-27 21:32: Haram,
  // with none below, could not be selected, and the pencil left in view edited Møre og Romsdal).
  // A region with none below is shown alone. The eye shows where it is without going in.
  const openRow = (r: MapRegion) => go(r.path);

  return (
    <main
      className="flex w-full flex-col"
      style={{ height: "calc(100vh - 56px)" }}
      data-regions-map-page=""
    >
      {/* As wide as the top bar, so the List | Map toggle stands under the menu (em68v2, owner
          2026-11-29 18:49). */}
      <TopBarWidth className="pt-8 md:pt-12">
        <RegionsHeader view="map" />
      </TopBarWidth>
      <div className="flex min-h-0 flex-1">
        <div className="relative min-w-0 flex-1">
          <UnitMap
            onReady={onReady}
            className="absolute inset-0"
            zoomAround={pointOf(features.features, (f) => f.properties.path === picked)}
          />
          {readError && (
            <p
              className="absolute left-1/2 top-4 -translate-x-1/2 rounded bg-red-50 px-3 py-2 text-sm text-red-700 shadow"
              role="alert"
            >
              The regions could not be read:{" "}
              {readError instanceof Error
                ? readError.message
                : String(readError)}
            </p>
          )}
        </div>
        <aside
          className="flex w-72 shrink-0 flex-col border-l text-sm"
          data-regions-map-side=""
        >
          <div className="min-h-0 flex-1 space-y-4 overflow-y-auto p-4">
            {/* The trail stands right above the selected region, so the place and its way up
                read together (owner 2026-11-27, as on the search's map). */}
            {trail}
            {selected && (
              <section
                className="relative rounded border-2 border-gray-900 bg-gray-50 p-3"
                data-regions-map-selection=""
              >
                <button
                  type="button"
                  className="absolute right-1.5 top-1.5 rounded p-1 text-gray-500 hover:bg-gray-200 hover:text-gray-900"
                  title="Up one level"
                  aria-label="Up one level"
                  onClick={() => go(parentOf(selected.path))}
                >
                  <X className="h-4 w-4" />
                </button>
                <p className="text-xs font-medium uppercase tracking-wide text-gray-500">
                  Selected region
                </p>
                <h2 className="mr-6 flex items-center gap-1 font-medium">
                  <span className="flex-1">
                    {selected.name}
                    <span className="ml-1.5 text-xs font-normal text-gray-500">
                      {selected.code ?? selected.path}
                    </span>
                  </span>
                  {editButton(selected, "Edit the centre")}
                </h2>
                <p className="mt-1 text-xs tabular-nums text-gray-600">
                  {selected.latitude != null && selected.longitude != null
                    ? `${selected.latitude}, ${selected.longitude}${selected.altitude != null ? `, ${selected.altitude} m` : ""}`
                    : "No centre"}
                </p>
              </section>
            )}
            {regions && regions.length === 0 && (
              <p className="text-gray-600" data-regions-map-empty="">
                There are no regions yet.{" "}
                <Link
                  href="/getting-started/upload-regions"
                  className="underline underline-offset-2"
                >
                  Upload regions
                </Link>
              </p>
            )}
            {/* Finds a region by name or code in both lists below; Enter goes into the first match,
                as a click on its row does. */}
            {children.length > 8 && (
              <div className="relative">
                <Search
                  className="pointer-events-none absolute left-2 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-gray-400"
                  aria-hidden
                />
                <input
                  type="text"
                  value={query}
                  onChange={(e) => setQuery(e.target.value)}
                  onKeyDown={(e) => {
                    const first = [...shownPlaced, ...shownUnplaced, ...elsewhere][0];
                    if (e.key === "Enter" && needle && first) go(first.path);
                    if (e.key === "Escape") setQuery("");
                  }}
                  placeholder="Find by name or code"
                  aria-label="Find a region by name or code"
                  className="w-full rounded border bg-white py-1 pl-7 pr-7 text-sm placeholder:text-gray-400 focus:outline-none focus:ring-1 focus:ring-gray-400"
                  data-regions-map-find=""
                />
                {query && (
                  <button
                    type="button"
                    className="absolute right-1 top-1/2 -translate-y-1/2 rounded p-0.5 text-gray-400 hover:bg-gray-100 hover:text-gray-900"
                    title="Clear"
                    aria-label="Clear the find field"
                    onClick={() => setQuery("")}
                  >
                    <X className="h-3.5 w-3.5" />
                  </button>
                )}
              </div>
            )}
            {/* Each region once: those on the map here, those without a centre under Not on the map. */}
            {/* A region with none below is shown alone on the map; the Selected box above is all
                there is to list, so its children list is left out rather than repeating it. */}
            {children.length > 0 && shownPlaced.length > 0 && (
              <section data-regions-map-children="">
                <h2 className="text-xs font-medium uppercase tracking-wide text-gray-500">
                  {needle
                    ? `${shownPlaced.length.toLocaleString()} of ${placed.length.toLocaleString()}`
                    : placed.length.toLocaleString()}{" "}
                  {at ? "subregions" : "regions"} on the map
                </h2>
                <ul className="mt-1 space-y-0.5">
                  {shownPlaced.map((r) => (
                    <li
                      key={r.path}
                      className={`flex items-center gap-1 rounded ${r.path === picked ? "bg-gray-100" : "hover:bg-gray-100"}`}
                      data-child-row={r.path}
                    >
                      <button
                        type="button"
                        className="min-w-0 flex-1 truncate rounded px-1.5 py-1 text-left"
                        onClick={() => openRow(r)}
                        title={`Go into ${r.name}`}
                        data-child-enter={r.path}
                      >
                        {r.name}
                        <span className="ml-1 text-xs text-gray-500">
                          {r.code ?? r.path}
                        </span>
                      </button>
                      {canAccessAdminTools && <span className="w-7 shrink-0" />}
                      {showButton(r)}
                    </li>
                  ))}
                </ul>
              </section>
            )}
            {children.length > 0 && shownUnplaced.length > 0 && (
              <section data-regions-not-on-map="">
                <h2 className="text-xs font-medium uppercase tracking-wide text-gray-500">
                  Not on the map: no centre
                </h2>
                <ul className="mt-1 space-y-0.5 text-gray-700">
                  {shownUnplaced.map((r) => (
                    <li
                      key={r.path}
                      className="flex items-center gap-1 rounded hover:bg-gray-100"
                      data-region-without-centre={r.path}
                    >
                      <button
                        type="button"
                        className="min-w-0 flex-1 truncate rounded px-1.5 py-1 text-left"
                        onClick={() => openRow(r)}
                        title={`Go into ${r.name}`}
                        data-child-enter={r.path}
                      >
                        {r.name}
                        <span className="ml-1 text-xs text-gray-500">
                          {r.code ?? r.path}
                        </span>
                      </button>
                      {editButton(r, "Place on the map")}
                      {showButton(r)}
                    </li>
                  ))}
                </ul>
              </section>
            )}
            {elsewhere.length > 0 && (
              <section data-regions-map-found-elsewhere="">
                <h2 className="text-xs font-medium uppercase tracking-wide text-gray-500">
                  {elsewhere.length === 50 ? "First 50" : elsewhere.length} found elsewhere
                </h2>
                <ul className="mt-1 space-y-0.5">
                  {elsewhere.map((r) => (
                    <li key={r.path} className="rounded hover:bg-gray-100" data-found-region={r.path}>
                      <button
                        type="button"
                        className="w-full rounded px-1.5 py-1 text-left"
                        onClick={() => go(r.path)}
                        title={`Go into ${r.name}`}
                      >
                        <span className="block truncate">
                          {r.name}
                          <span className="ml-1 text-xs text-gray-500">{r.code ?? r.path}</span>
                        </span>
                        <span className="block truncate text-xs text-gray-500">{trailOf(r.path)}</span>
                      </button>
                    </li>
                  ))}
                </ul>
              </section>
            )}
            {needle && shownPlaced.length + shownUnplaced.length + elsewhere.length === 0 && (
              <p className="text-gray-600">
                No region here matches “{query.trim()}”.
              </p>
            )}
          </div>
        </aside>
      </div>
      {editing && (
        <RegionCentreDialog
          region={editing}
          editing
          onClose={() => setEditing(null)}
          onSaved={() => {
            setEditing(null);
            // The dots are drawn from the centres, so the region moves at once.
            void reloadRegions();
          }}
        />
      )}
    </main>
  );
}
