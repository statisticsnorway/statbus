"use client";

import React, { Suspense, useCallback, useState } from "react";
import { useAtom, useAtomValue } from "jotai";
import useSWR from "swr";
import { numberOfRegionsAtomAsync } from "@/atoms/getting-started";
import { restClientAtom } from "@/atoms/rest-client";
import { InfoBox } from "@/components/info-box";
import {
  UploadCSVForm,
  type UploadPreview,
} from "@/app/getting-started/upload-csv-form";
import { ExampleDownloads } from "@/app/getting-started/example-downloads";
import { regionsExcelBlob } from "@/app/regions/regions-excel";
import { parseCsvRecords } from "@/app/getting-started/upload-csv-check";
import Link from "next/link";
import type { Database } from "@/lib/database.types";
import { buttonVariants } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import {
  fetchWithAuthRefresh,
  getBrowserRestClient,
} from "@/context/RestClientStore";
import {
  previewRegionUpload,
  type RegionChange,
  type StoredRegion,
} from "./region-upload-preview";

/** The regions stored now, as the upload view reads and writes them. */
async function fetchStoredRegions(): Promise<StoredRegion[]> {
  const client = await getBrowserRestClient();
  const response = await fetchWithAuthRefresh(`${client.url}/region_upload`, {
    headers: { Accept: "application/json" },
  });
  if (!response.ok)
    throw new Error(`Reading the regions failed (${response.status})`);
  return (await response.json()) as StoredRegion[];
}

/** A region the file marks missing that units use now (public.region_unit_count). */
interface RegionInUse {
  path: string;
  name: string;
  units: number;
}

/**
 * The regions among `paths` in the current region list that units use: marking one missing is
 * refused until they are moved to no region (admin.region_missing_is_unused).
 */
async function fetchRegionsInUse(paths: string[]): Promise<RegionInUse[]> {
  if (paths.length === 0) return [];
  const client = await getBrowserRestClient();
  const { data: settings, error: settingsError } = await client
    .from("settings")
    .select("region_version_id")
    .maybeSingle();
  if (settingsError) throw settingsError;
  let query = client
    .from("region")
    // region_unit_count is a computed field (public.region_unit_count): the generated types list
    // it under Functions, not in the region row, so the select names it and overrideTypes types
    // it from that generated function.
    .select("path, name, region_unit_count" as "path, name")
    .in("path", paths);
  if (settings?.region_version_id)
    query = query.eq("version_id", settings.region_version_id);
  const { data, error } = await query.overrideTypes<
    {
      region_unit_count: Database["public"]["Functions"]["region_unit_count"]["Returns"];
    }[]
  >();
  if (error) throw error;
  return data
    .filter((r) => r.region_unit_count > 0)
    .map((r) => ({ path: r.path, name: r.name, units: r.region_unit_count }));
}

/** Moves the units on each region to no region (public.region_release_units). */
async function releaseRegions(regions: RegionInUse[]): Promise<void> {
  const client = await getBrowserRestClient();
  for (const region of regions) {
    const { error } = await client.rpc("region_release_units", {
      path: region.path,
    });
    if (error) throw new Error(error.message);
  }
}

const units = (n: number) =>
  `${n.toLocaleString()} ${n === 1 ? "unit" : "units"}`;

/** One group of the check's summary: its count, and its first rows by name. */
function ChangeList({
  title,
  rows,
  show,
}: {
  title: string;
  rows: RegionChange[];
  show: (r: RegionChange) => string;
}) {
  if (rows.length === 0) return null;
  const shown = rows.slice(0, 5);
  return (
    <li>
      <span className="font-medium tabular-nums">
        {rows.length.toLocaleString()}
      </span>{" "}
      {title}
      <span className="text-gray-600">
        {": "}
        {shown.map(show).join(", ")}
        {rows.length > shown.length &&
          `, and ${(rows.length - shown.length).toLocaleString()} more`}
      </span>
    </li>
  );
}

/**
 * The check step (owner 2026-11-26, 5yxn4w): what a chosen file would do to the regions stored
 * now, before anything is stored. A file with errors cannot be stored; the rows to fix are named
 * by line. A file that changes nothing has nothing to store.
 */
const checkRegionFile: UploadPreview = async (csv) => {
  const records = parseCsvRecords(csv);
  const [header, ...rows] = records;
  const preview = previewRegionUpload(
    header?.fields ?? [],
    rows,
    await fetchStoredRegions()
  );
  const changes =
    preview.added.length +
    preview.renamed.length +
    preview.coordinatesSet.length +
    preview.coordinatesMoved.length +
    preview.kindChanged.length;
  const canUpload = preview.errors.length === 0 && changes > 0;
  // 8rjgej: a region the file marks missing while units use it. The database refuses it until the
  // units are moved to no region (public.region_release_units); Upload does that first, on the
  // person's word, as its label says.
  const inUse = canUpload
    ? await fetchRegionsInUse(
        preview.kindChanged
          .filter((r) => r.kind === "missing")
          .filter((r) => !preview.added.some((a) => a.path === r.path))
          .map((r) => r.path)
      )
    : [];
  const unitsInUse = inUse.reduce((sum, r) => sum + r.units, 0);
  const summary = (
    <div className="space-y-2" data-region-upload-check="">
      <ul className="space-y-1">
        <li>
          <span className="font-medium tabular-nums">
            {preview.rows.toLocaleString()}
          </span>{" "}
          {preview.rows === 1 ? "row" : "rows"} in the file
        </li>
        <ChangeList
          title="new regions"
          rows={preview.added}
          show={(r) => `${r.path} ${r.name}`}
        />
        <ChangeList
          title="names changed"
          rows={preview.renamed}
          show={(r) => `${r.path} ${r.oldName} → ${r.name}`}
        />
        <ChangeList
          title="get coordinates"
          rows={preview.coordinatesSet}
          show={(r) => `${r.path} ${r.name}`}
        />
        <ChangeList
          title="coordinates moved"
          rows={preview.coordinatesMoved}
          show={(r) => `${r.path} ${r.name}`}
        />
        <ChangeList
          title="kinds set"
          rows={preview.kindChanged}
          show={(r) => `${r.path} ${r.name} (${r.kind})`}
        />
        {preview.unchanged > 0 && (
          <li>
            <span className="font-medium tabular-nums">
              {preview.unchanged.toLocaleString()}
            </span>{" "}
            unchanged
          </li>
        )}
        {preview.notInFile > 0 && (
          <li>
            <span className="font-medium tabular-nums">
              {preview.notInFile.toLocaleString()}
            </span>{" "}
            regions not in the file, which stay as they are
          </li>
        )}
      </ul>
      {inUse.length > 0 && (
        <div
          className="rounded border border-amber-300 bg-amber-50 p-2 text-amber-900"
          data-region-upload-in-use=""
        >
          <ul className="space-y-1">
            {inUse.map((r) => (
              <li key={r.path} data-region-in-use={r.path}>
                {units(r.units)} use {r.path} {r.name}; marking it missing moves
                them to no region.
              </li>
            ))}
          </ul>
          <p className="mt-1">
            Upload first moves {unitsInUse === 1 ? "it" : "them"}: each keeps
            its country, and its history records the move. Then the file is
            stored.
          </p>
        </div>
      )}
      {preview.errors.length > 0 && (
        <div
          className="rounded border border-red-200 bg-red-50 p-2 text-red-800"
          data-region-upload-errors=""
        >
          <p className="font-medium">
            {/* A header problem is the file's columns, not a row (owner 2026-11-27 21:56). */}
            {preview.errors.every((e) => e.line === 1)
              ? "The file's columns need fixing before it can be stored:"
              : `${preview.errors.length.toLocaleString()} ${preview.errors.length === 1 ? "row needs" : "rows need"} fixing before the file can be stored:`}
          </p>
          <ul className="mt-1 list-disc pl-5">
            {preview.errors.slice(0, 20).map((e) => (
              <li key={`${e.line}:${e.message}`}>
                {e.line === 1 ? e.message : `Line ${e.line}: ${e.message}`}
              </li>
            ))}
          </ul>
          {preview.errors.length > 20 && (
            <p>and {(preview.errors.length - 20).toLocaleString()} more.</p>
          )}
        </div>
      )}
      {preview.errors.length === 0 && changes === 0 && (
        <p className="text-gray-600" data-region-upload-no-change="">
          The file changes nothing: every region in it is already as the file
          says.
        </p>
      )}
    </div>
  );
  return {
    summary,
    canUpload,
    first:
      inUse.length > 0
        ? {
            label: `Move ${units(unitsInUse)} to no region and upload`,
            run: () => releaseRegions(inUse),
          }
        : undefined,
  };
};

const RegionsCountDisplay = () => {
  const [numberOfRegions, refreshRegions] = useAtom(numberOfRegionsAtomAsync);

  const memoizedRefreshRelevantCounts = useCallback(async () => {
    refreshRegions(); // refreshRegions from useAtom is stable
  }, [refreshRegions]);

  return (
    <>
      {typeof numberOfRegions === "number" && numberOfRegions > 0 && (
        <InfoBox>
          <div className="flex justify-between items-center">
            <p>There are already {numberOfRegions} regions defined</p>
            <Link
              href="/regions"
              target="_blank"
              className={buttonVariants({ variant: "outline" })}
            >
              View all
            </Link>
          </div>
        </InfoBox>
      )}
      <UploadCSVForm
        uploadView="region_upload"
        nextPage="/getting-started/upload-custom-sectors"
        refreshRelevantCounts={memoizedRefreshRelevantCounts}
        preview={checkRegionFile}
        canSkip={typeof numberOfRegions === "number" && numberOfRegions > 0}
      />
    </>
  );
};

const RegionsCountSkeleton = () => (
  <>
    <div className="animate-pulse">
      <div className="h-10 bg-gray-200 rounded mb-4"></div>{" "}
      {/* Placeholder for InfoBox */}
    </div>
    {/* Placeholder for UploadCSVForm, or it can be outside Suspense if it doesn't depend on the count */}
    <div className="bg-ssb-light p-6 animate-pulse">
      <div className="h-6 bg-gray-200 rounded w-1/4 mb-4"></div> {/* Label */}
      <div className="h-10 bg-gray-200 rounded mb-4"></div> {/* Input */}
      <div className="h-10 bg-gray-200 rounded w-1/4"></div> {/* Button */}
    </div>
  </>
);

export default function UploadRegionsPage() {
  const client = useAtomValue(restClientAtom);
  // The Advanced switch (owner 2026-12-17, 5necw2): off, the page tells only what most countries
  // need, path and name; on, also each region's kind and its centre, for a country that comes to
  // need them. It starts on when a region already has a centre or a kind other than regular.
  const { data: anyAdvanced } = useSWR(
    client ? ["regions:any-advanced"] : null,
    async () => {
      const { data: rows, error } = await client!
        .from("region")
        .select("id")
        .or("latitude.not.is.null,kind.neq.regular")
        .limit(1);
      if (error) throw error;
      return (rows ?? []).length > 0;
    }
  );
  const [chosen, setChosen] = useState<boolean | null>(null);
  const advanced = chosen ?? anyAdvanced ?? false;

  return (
    <section className="space-y-8">
      <h1 className="text-center text-2xl">Upload Regions</h1>
      <p>
        Upload a CSV or Excel file with the regions you use in your analysis. A
        chosen file is checked at once: you see what it would add and change,
        and nothing is stored until you press Upload.
      </p>
      <Suspense fallback={<RegionsCountSkeleton />}>
        <RegionsCountDisplay />
      </Suspense>
      <section className="space-y-3" data-upload-regions-file="">
        {/* The Advanced switch on the heading of what it changes, the file's description (owner
            2026-11-26): the upload itself takes every column either way. */}
        <div className="flex items-center justify-between border-b pb-2">
          <h2 className="font-medium">What is a regions file?</h2>
          <div className="flex items-center gap-2">
            <Label htmlFor="upload-regions-advanced">Advanced</Label>
            <Switch
              id="upload-regions-advanced"
              checked={advanced}
              onCheckedChange={setChosen}
              data-upload-regions-advanced=""
            />
          </div>
        </div>
        <div className="space-y-3 text-sm">
          {/* The columns every country needs, and the kind and coordinates with Advanced on. The
                columns are those of the view public.region_upload. */}
          <p className="mb-1">
            One row per region, with{" "}
            {advanced ? "these columns" : "two columns"}:
          </p>
          <ul className="list-disc pl-6">
            <li>
              <code>path</code>: the region&apos;s code, with its parent&apos;s
              code in front, separated by a dot (<code>46</code> for a county,{" "}
              <code>46.4601</code> for a municipality in it). A parent comes
              before its children.
            </li>
            <li>
              <code>name</code>: the region&apos;s name.
            </li>
            {advanced && (
              <>
                {/* public.region_kind (5necw2). */}
                <li>
                  <code>kind</code>: what the code is to a unit.{" "}
                  <code>regular</code> for a region that is a place on the map,{" "}
                  <code>auxiliary</code> for a real code that is no place on the
                  map (continental shelf, sea areas, air space, abroad), and{" "}
                  <code>missing</code> for the code that means the region is
                  unknown (such as 99 Uoppgitt), which the import stores as no
                  region. Optional; a region without one is regular.
                </li>
                <li>
                  <code>latitude</code>: degrees north, from -90 to 90, up to
                  six decimals.
                </li>
                <li>
                  <code>longitude</code>: degrees east, from -180 to 180, up to
                  six decimals.
                </li>
                <li>
                  <code>altitude</code>: metres above sea level, zero or more,
                  one decimal. Optional.
                </li>
              </>
            )}
          </ul>
          {/* A file changes only what it gives (admin.region_upload_upsert, test/sql/414). */}
          <p>
            A file changes only what it gives. Regions not in the file, and
            cells left empty, keep what they have.
            {advanced && (
              <>
                {" "}
                To add kinds or coordinates to the regions you have, a file of{" "}
                <code>path</code> and those columns is enough; the names stay.
                Start from the regions you have (View all, then Download as CSV
                or Excel), fill in the kinds and coordinates you know, and
                upload it here. One region at a time: Regions, with Advanced on,
                has Edit on each row, and the Regions map has it on the selected
                region; a centre is removed there.
              </>
            )}
          </p>
          <div className="flex flex-col gap-1">
            <ExampleDownloads
              csvHref="/demo/regions_demo.csv"
              label="Example file"
              toExcel={regionsExcelBlob}
            />
            {advanced && (
              <>
                <ExampleDownloads
                  csvHref="/demo/regions_advanced_demo.csv"
                  label="Example file with every column"
                  toExcel={regionsExcelBlob}
                />
                <ExampleDownloads
                  csvHref="/demo/regions_with_centre_demo.csv"
                  label="Example file of coordinates for listed regions"
                  toExcel={regionsExcelBlob}
                />
              </>
            )}
          </div>
        </div>
      </section>
    </section>
  );
}
