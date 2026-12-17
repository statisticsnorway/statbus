"use client";
import React, { useState } from "react";
import { Map as MapIcon, MapPin, Pencil } from "lucide-react";
import { Table, TableBody, TableHeader, TableRow, TableCell } from "@/components/ui/table";
import { usePermission } from "@/atoms/auth";
import type { Tables } from "@/lib/database.types";
import { RegionCentreDialog } from "./region-centre-dialog";
import { REGION_KIND_LABEL } from "./region-kinds";

/**
 * The regions: code, name and level, the columns every country needs. With `advanced` on (owner
 * 2026-12-17, 5necw2), the Kind column says what each code is to a unit (public.region_kind), as the
 * note above the table explains, and one Coordinates column sums up the region's centre (latitude,
 * longitude, and the altitude when set) with Show and Edit; a regular region without a centre offers
 * Place on map, in words, to those who may change regions (owner 2026-11-26, 5yxn4w). All open the
 * location dialog the unit's form uses; Edit and Place on map save the centre to public.region.
 */
const RegionTable = ({
  regions,
  onChanged,
  advanced,
}: RegionTableProps & { onChanged?: () => void; advanced: boolean }) => {
  const { canAccessAdminTools } = usePermission();
  const [opened, setOpened] = useState<{ region: Tables<"region">; editing: boolean } | null>(null);

  return (
    <>
      <Table className="font-sans">
        <TableHeader className="bg-gray-50">
          <TableRow>
            <TableCell>Code</TableCell>
            <TableCell>Name</TableCell>
            <TableCell className="text-right">Level</TableCell>
            {advanced && (
              <>
                <TableCell>Kind</TableCell>
                <TableCell className="text-right">
                  Coordinates <span className="text-xs font-normal text-gray-500">(lat, lon, alt)</span>
                </TableCell>
              </>
            )}
          </TableRow>
        </TableHeader>
        <TableBody>
          {regions.map((region: Tables<"region">) => {
            const { id, code, path, name, level, latitude, longitude, altitude, kind } = region;
            const placed = latitude != null && longitude != null;
            // Only a regular region has a centre to show or set (public.region_kind): a code outside
            // any region, or the code for no region, says so instead.
            const isRegular = kind === "regular";
            return (
              <TableRow key={id} data-region-row={String(path)}>
                <TableCell className="py-3 lg:w-36">{code}</TableCell>
                <TableCell className="py-3 overflow-hidden text-ellipsis whitespace-nowrap lg:max-w-72 max-w-52">
                  {name}
                </TableCell>
                <TableCell className="py-3 text-right tabular-nums">{level}</TableCell>
                {advanced && (
                <TableCell
                  className={isRegular ? "py-3 text-gray-500" : "py-3 font-medium"}
                  data-region-kind-cell={kind}
                >
                  {REGION_KIND_LABEL[kind]}
                </TableCell>
                )}
                {advanced && (
                  <TableCell className="py-1.5 text-right" data-region-coordinates="" data-region-kind={kind}>
                    {!isRegular ? (
                      <span className="text-gray-500">
                        {kind === "auxiliary" ? "No place on the map" : "Stored as no region"}
                      </span>
                    ) : !placed ? (
                      // No centre yet: nothing to show, so one action in words (owner 2026-12-17).
                      <span className="inline-flex items-center gap-2">
                        <span className="text-gray-500">Not set</span>
                        {canAccessAdminTools && (
                          <button
                            type="button"
                            className="inline-flex items-center gap-1 rounded border px-2 py-1 text-sm text-gray-800 hover:bg-gray-100"
                            onClick={() => setOpened({ region, editing: true })}
                            aria-label={`Place ${name} on the map`}
                            data-region-edit=""
                            data-region-place=""
                          >
                            <MapPin className="h-4 w-4" aria-hidden="true" />
                            Place on map
                          </button>
                        )}
                      </span>
                    ) : (
                    <span className="inline-flex items-center gap-1">
                      {/* All three always, in the header's order; a missing altitude is a grey dot,
                          so its place shows without words (owner 2026-11-26). */}
                      <span className="tabular-nums">
                        {latitude}, {longitude},{" "}
                        {altitude ?? <span className="text-gray-400" title="Altitude not set">·</span>}
                      </span>
                      <button
                        type="button"
                        className="ml-1 rounded p-1.5 text-gray-600 hover:bg-gray-100 hover:text-gray-900"
                        onClick={() => setOpened({ region, editing: false })}
                        title="Show on the map"
                        aria-label={`Show ${name} on the map`}
                        data-region-show=""
                      >
                        <MapIcon className="h-4 w-4" />
                      </button>
                      {canAccessAdminTools && (
                        <button
                          type="button"
                          className="rounded p-1.5 text-gray-600 hover:bg-gray-100 hover:text-gray-900"
                          onClick={() => setOpened({ region, editing: true })}
                          title="Edit the centre"
                          aria-label={`Edit the centre of ${name}`}
                          data-region-edit=""
                        >
                          <Pencil className="h-4 w-4" />
                        </button>
                      )}
                    </span>
                    )}
                  </TableCell>
                )}
              </TableRow>
            );
          })}
        </TableBody>
      </Table>
      {opened && (
        <RegionCentreDialog
          region={opened.region}
          editing={opened.editing}
          onClose={() => setOpened(null)}
          onSaved={() => {
            setOpened(null);
            onChanged?.();
          }}
        />
      )}
    </>
  );
};
export default RegionTable;
