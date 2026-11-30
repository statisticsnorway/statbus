"use client";

import type { Map as MapLibreMap } from "maplibre-gl";
import { UNIT_TYPE_LABEL, type MapUnitType, type RegionFeatureProperties } from "@/components/map/map-data";
import { cssColour } from "@/components/map/unit-map";
import { SpiderLegs } from "@/components/map/spider-legs";

/** A circle's radius as the map draws it (page.tsx scaleToView): the area follows the count, the largest in view 28 px. */
function circleRadius(total: number, top: number): number {
  return 4 + (Math.sqrt(total) / Math.sqrt(Math.max(top, 1))) * 24;
}

/**
 * The type counts of each region, drawn as legs from its circle (owner 2026-11-24, z2qt08): with
 * several unit types picked a circle is grey and its number the sum, so each circle gets one leg
 * per picked type to a pill in that type's colour with its count (SpiderLegs, shared with
 * Reports → Map).
 */
export function RegionSpiders({
  map,
  features,
  unitTypes,
  focus,
  onPick,
}: {
  map: MapLibreMap;
  features: GeoJSON.Feature<GeoJSON.Point, RegionFeatureProperties>[];
  unitTypes: readonly MapUnitType[];
  /** The region whose preview is open: it keeps its legs when the others are left out. */
  focus: string | null;
  onPick: (feature: GeoJSON.Feature<GeoJSON.Point, RegionFeatureProperties>) => void;
}) {
  const byPath = new Map(features.map((f) => [f.properties.path, f]));
  return (
    <SpiderLegs
      map={map}
      points={features.map((f) => ({
        path: f.properties.path,
        name: f.properties.name,
        total: f.properties.total,
        coordinates: f.geometry.coordinates as [number, number],
        values: Object.fromEntries(unitTypes.map((t) => [t, f.properties[t]])),
      }))}
      legs={unitTypes.map((t) => ({ key: t, colour: cssColour(`--color-${t}-500`), name: UNIT_TYPE_LABEL[t].toLowerCase() }))}
      focus={focus}
      radius={circleRadius}
      onPick={(p) => onPick(byPath.get(p.path)!)}
    />
  );
}
