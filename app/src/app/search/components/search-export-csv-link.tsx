"use client";

import { useState } from "react";
import { buttonVariants } from "@/components/ui/button";
import { Download, Loader2, X } from "lucide-react";
import { cn } from "@/lib/utils";
import { useAtomValue } from "jotai";
import { searchResultAtom, derivedApiSearchParamsAtom } from "@/atoms/search";
import {
  DropdownMenu,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuSub,
  DropdownMenuSubContent,
  DropdownMenuSubTrigger,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { externalIdentTypesAtom, statDefinitionsAtom } from "@/atoms/base-data";
import { EXPORT_PRESETS, columnsParam, type ExportColumnCodes } from "@/app/search/export/export-columns";
import { ExportColumnsDialog } from "./export-columns-dialog";
import { DownloadMenuContent } from "@/components/download-menu";
import { excelUnavailableReason, formatRowCount } from "@/components/download-menu-text";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Progress } from "@/components/ui/progress";
import {
  EXCEL_CONFIRM_ROWS,
  exportBaseName,
} from "@/app/search/export/export-query";
import {
  formatExportProgress,
  isExportActive,
  useStatisticalUnitExport,
} from "@/app/search/export/use-statistical-unit-export";

/**
 * Search result export (STATBUS-421). One streaming request to the server's
 * COPY export route (`/api/search/export`, the user's own role), written to
 * disk as it arrives, with row and byte progress, cancellation, and honest
 * failure reporting: an incomplete export is never saved.
 */
export function ExportCSVLink() {
  const searchResult = useAtomValue(searchResultAtom);
  const searchParams = useAtomValue(derivedApiSearchParamsAtom);
  const externalIdentTypes = useAtomValue(externalIdentTypesAtom);
  const statDefinitions = useAtomValue(statDefinitionsAtom);
  const { progress, startExport, cancelExport } = useStatisticalUnitExport();
  // afs5jm: the columns the Excel download waiting for confirmation asks for (null is every column).
  const [confirmLargeXlsx, setConfirmLargeXlsx] = useState<{ columns: string | null } | null>(null);
  const [customizeOpen, setCustomizeOpen] = useState(false);

  if (!searchResult?.total) {
    return null;
  }

  const total = searchResult.total;
  const filenameBase = exportBaseName(searchParams.get("unit_type"));

  // The installation's identifier and statistic columns, in the export's order (afs5jm).
  const codes: ExportColumnCodes = {
    externalIdentCodes: externalIdentTypes.map((type) => type.code).filter((code): code is string => code != null),
    statCodes: statDefinitions.map((stat) => stat.code).filter((code): code is string => code != null),
  };

  const begin = (format: "csv" | "xlsx", columns: string | null = null) =>
    startExport({
      format,
      searchParams,
      filenameBase,
      expectedTotal: total,
      columns,
    });

  const download = (format: "csv" | "xlsx", columns: string | null) => {
    if (format === "xlsx" && total > EXCEL_CONFIRM_ROWS) {
      setConfirmLargeXlsx({ columns });
    } else {
      void begin(format, columns);
    }
  };

  if (isExportActive(progress)) {
    const percent =
      progress.expectedRows != null && progress.expectedRows > 0
        ? Math.min(100, (progress.rowsReceived / progress.expectedRows) * 100)
        : null;
    return (
      <div className="flex items-center gap-2">
        <div className="flex flex-col gap-1">
          <span className="text-xs text-gray-500">
            <Loader2 className="inline h-3 w-3 mr-1 animate-spin" />
            {formatExportProgress(progress)}
          </span>
          {percent != null && <Progress value={percent} className="h-1 w-48" />}
        </div>
        <button
          onClick={cancelExport}
          className="text-gray-400 hover:text-gray-600"
          title="Cancel download"
        >
          <X className="h-3 w-3" />
        </button>
      </div>
    );
  }

  if (progress.phase === "error") {
    return (
      <div className="flex items-center gap-2">
        <span
          className="text-xs text-red-600 max-w-80"
          title={progress.error}
          role="alert"
        >
          {formatExportProgress(progress)}
        </span>
        <button
          onClick={cancelExport}
          className="text-gray-400 hover:text-gray-600"
          title="Dismiss"
        >
          <X className="h-3 w-3" />
        </button>
      </div>
    );
  }

  const excelUnavailable = excelUnavailableReason(total) !== null;

  return (
    <>
      <DropdownMenu>
        <DropdownMenuTrigger
          className={cn(
            buttonVariants({ variant: "outline", size: "sm" }),
            "flex items-center space-x-2"
          )}
        >
          <Download size={17} />
          <span>Download</span>
        </DropdownMenuTrigger>
        <DownloadMenuContent
          rows={total}
          onCsv={() => download("csv", null)}
          onExcel={excelUnavailable ? () => {} : () => download("xlsx", null)}
          extra={
            <>
              {/* afs5jm: presets download at once, in the format picked; All columns is above. */}
              <DropdownMenuSeparator />
              <DropdownMenuLabel className="font-normal text-zinc-500">Only some columns</DropdownMenuLabel>
              {EXPORT_PRESETS.filter((preset) => preset.columns !== null).map((preset) => {
                const columns = columnsParam(preset.columns!(codes));
                return (
                  <DropdownMenuSub key={preset.key}>
                    <DropdownMenuSubTrigger data-export-preset={preset.key}>{preset.label}</DropdownMenuSubTrigger>
                    <DropdownMenuSubContent>
                      <DropdownMenuItem onClick={() => download("csv", columns)}>CSV</DropdownMenuItem>
                      <DropdownMenuItem
                        disabled={excelUnavailable}
                        onClick={() => download("xlsx", columns)}
                      >
                        Excel (.xlsx)
                      </DropdownMenuItem>
                    </DropdownMenuSubContent>
                  </DropdownMenuSub>
                );
              })}
              <DropdownMenuItem data-export-customize="" onClick={() => setCustomizeOpen(true)}>
                Customize columns…
              </DropdownMenuItem>
            </>
          }
        />
      </DropdownMenu>

      <ExportColumnsDialog
        open={customizeOpen}
        onOpenChange={setCustomizeOpen}
        codes={codes}
        excelUnavailable={excelUnavailableReason(total)}
        onDownload={(columns, format) => download(format, columnsParam(columns))}
      />

      <AlertDialog
        open={confirmLargeXlsx !== null}
        onOpenChange={(open) => !open && setConfirmLargeXlsx(null)}
      >
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Large Excel export</AlertDialogTitle>
            <AlertDialogDescription>
              This export has {formatRowCount(total)} rows. Excel struggles to
              open workbooks above {formatRowCount(EXCEL_CONFIRM_ROWS)} rows —
              the workbook is written to disk as it downloads, but opening it in
              Excel may be slow. CSV is recommended for large exports.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Use CSV instead</AlertDialogCancel>
            <AlertDialogAction
              onClick={() => {
                const columns = confirmLargeXlsx?.columns ?? null;
                setConfirmLargeXlsx(null);
                void begin("xlsx", columns);
              }}
            >
              Build Excel anyway
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
