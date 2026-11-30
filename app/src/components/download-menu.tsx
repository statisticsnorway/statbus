"use client";

import type { ReactNode } from "react";
import {
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
} from "@/components/ui/dropdown-menu";
import { downloadMenuHeading, excelUnavailableReason } from "./download-menu-text";

/**
 * The choices of a Download menu (f69jcx): how many rows it downloads, stated once when known, then
 * CSV and Excel as equal choices. Excel is disabled, with the reason, when the rows exceed one sheet.
 * Used by the search, a unit's history and an import job's data.
 */
export function DownloadMenuContent({
  rows,
  onCsv,
  onExcel,
  extra,
  rowsMenu,
}: {
  readonly rows?: number | null;
  readonly onCsv: () => void;
  readonly onExcel: () => void;
  /** Further choices after the formats, e.g. a chart's PNG. */
  readonly extra?: ReactNode;
  /**
   * What the row count line opens, when a menu lets the person adapt the download (the search's
   * columns, afs5jm): given the heading text, it renders the line as a submenu in its place.
   */
  readonly rowsMenu?: (heading: string) => ReactNode;
}) {
  const heading = downloadMenuHeading(rows);
  const excelReason = excelUnavailableReason(rows);
  return (
    <DropdownMenuContent align="end" data-download-menu>
      {heading && (
        <>
          {rowsMenu ? (
            rowsMenu(heading)
          ) : (
            <DropdownMenuLabel className="font-semibold text-zinc-900" data-download-rows>
              {heading}
            </DropdownMenuLabel>
          )}
          <DropdownMenuSeparator />
        </>
      )}
      <DropdownMenuItem onClick={onCsv}>CSV</DropdownMenuItem>
      <DropdownMenuItem onClick={onExcel} disabled={excelReason !== null} title={excelReason ?? undefined}>
        Excel (.xlsx)
        {excelReason && <span className="ml-2 text-xs text-zinc-500">{excelReason}</span>}
      </DropdownMenuItem>
      {extra}
    </DropdownMenuContent>
  );
}
