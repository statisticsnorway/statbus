"use client";

import React from "react";
import { Download, Loader2, X } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { useProgressDownload, formatDownloadProgress } from "@/hooks/use-progress-download";
import { excelUnavailableReason, formatRowCount } from "@/components/download-menu-text";
import { importJobDownloadSections, type ImportJobDownloadCounts } from "@/lib/import-download-sections";
import { IMPORT_DOWNLOAD_FILENAME_SUFFIX, type ImportDownloadFilter } from "@/lib/import-download-query";

/**
 * An import job's one Download button (6xfw8b): a menu with a heading per kind of rows the job has
 * (importJobDownloadSections), each with CSV and Excel. Progress with Cancel while running.
 */
export function ImportJobDownloadMenu({
  slug,
  counts,
  className,
}: {
  readonly slug: string;
  readonly counts: ImportJobDownloadCounts;
  readonly className?: string;
}) {
  const { progress, startDownload, cancelDownload } = useProgressDownload();
  const sections = importJobDownloadSections(counts);

  const download = (filter: ImportDownloadFilter, format: "csv" | "xlsx") => {
    const url = `/api/import/download?slug=${encodeURIComponent(slug)}&filter=${encodeURIComponent(filter)}&format=${format}`;
    startDownload(url, `${slug}${IMPORT_DOWNLOAD_FILENAME_SUFFIX[filter]}.${format}`);
  };

  if (progress.phase === "error") {
    return (
      <div className="flex items-center gap-1">
        <span className="text-xs text-red-600" title={progress.error} role="alert">
          {formatDownloadProgress(progress)}
        </span>
        <button onClick={cancelDownload} className="text-gray-400 hover:text-gray-600" title="Dismiss">
          <X className="h-3 w-3" />
        </button>
      </div>
    );
  }

  if (progress.phase === "downloading") {
    return (
      <div className="flex items-center gap-1">
        <span className="text-xs text-gray-500 animate-pulse">
          <Loader2 className="inline h-3 w-3 mr-1 animate-spin" />
          {formatDownloadProgress(progress)}
        </span>
        <button onClick={cancelDownload} className="text-gray-400 hover:text-gray-600" title="Cancel download">
          <X className="h-3 w-3" />
        </button>
      </div>
    );
  }

  if (sections.length === 0) return null;

  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button variant="outline" size="sm" className={className} data-import-job-download>
          <Download className="h-4 w-4 mr-1" />
          Download
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end" data-download-menu>
        {sections.map((section, index) => {
          const excelReason = excelUnavailableReason(section.rows);
          return (
            <React.Fragment key={section.filter}>
              {index > 0 && <DropdownMenuSeparator />}
              <DropdownMenuLabel className="font-semibold text-zinc-900" data-download-section={section.filter}>
                {section.label} ({formatRowCount(section.rows)})
              </DropdownMenuLabel>
              <DropdownMenuItem className="pl-6" onClick={() => download(section.filter, "csv")}>
                CSV
              </DropdownMenuItem>
              <DropdownMenuItem
                className="pl-6"
                onClick={() => download(section.filter, "xlsx")}
                disabled={excelReason !== null}
                title={excelReason ?? undefined}
              >
                Excel (.xlsx)
                {excelReason && <span className="ml-2 text-xs text-zinc-500">{excelReason}</span>}
              </DropdownMenuItem>
            </React.Fragment>
          );
        })}
      </DropdownMenuContent>
    </DropdownMenu>
  );
}
