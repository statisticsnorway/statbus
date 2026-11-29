"use client";

import React, { useRef, useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { AlertTriangle, FileSpreadsheet, X } from "lucide-react";
import type { FilePreview } from "@/lib/excel-to-csv";
import { cn } from "@/lib/utils";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";
import {
  chooseColumnUse,
  columnUse,
  columnUseOptions,
  ignoredValidityColumns,
  type ColumnChoices,
  type ColumnUse,
  type UploadColumn,
} from "./upload-columns";

/** What each answer does, shown on hover. */
const MEANING = {
  use: "The column is imported: a filled cell sets the value.",
  ignore: "The column is not imported, as if the file did not have it.",
  keep: "An empty cell keeps the value already stored.",
  clear: "An empty cell clears the value already stored.",
} as const;

/** A small two-way switch, as Change | Remove in the edit forms. */
function Switch<T extends string>({
  label,
  name,
  value,
  options,
  onChange,
}: {
  label: string;
  name: string;
  value: T;
  options: readonly {
    value: T;
    text: string;
    meaning: string;
    warn?: boolean;
  }[];
  onChange: (value: T) => void;
}) {
  return (
    <span
      role="radiogroup"
      aria-label={label}
      data-switch={name}
      className="inline-flex rounded border border-zinc-200 bg-zinc-100 p-px"
    >
      {options.map((option) => {
        const on = option.value === value;
        return (
          <button
            key={option.value}
            type="button"
            role="radio"
            aria-checked={on}
            data-switch-option={option.value}
            title={option.meaning}
            onClick={() => !on && onChange(option.value)}
            className={cn(
              "rounded-sm px-1 leading-4 text-zinc-500",
              on && "bg-white font-medium text-zinc-900 shadow-sm",
              on && option.warn && "text-amber-800",
              !on && "hover:text-zinc-900"
            )}
          >
            {option.text}
          </button>
        );
      })}
    </span>
  );
}
/**
 * The chosen file before it is sent (dbmsxy, owner 2026-11-29): its name, Simple | Advanced, and its
 * first rows under a header that says what the import does with each column: use or ignore.
 *
 * A column the import does not know is ignored, and Upload waits until the person ticks "OK to
 * ignore" under it (so nothing is dropped silently). A date column the import ignores has a warning
 * beside it, since the file's dates are then not used. Advanced asks two questions on the columns
 * whose empty cell may clear a stored value: use or ignore the column, and, if used, whether an
 * empty cell keeps or clears the stored value.
 * The table widens past the page column when it has more columns than fit.
 */
export function UploadFilePreview({
  preview,
  columns,
  refused,
  clearable,
  advanced,
  onAdvancedChange,
  choices,
  onChoicesChange,
  onCancel,
}: {
  preview: FilePreview;
  /** The file's header, each column known to the import or not (uploadColumns). */
  columns: UploadColumn[];
  /** Columns the import refuses (2tsdqp); named in the refusal below the preview. */
  refused: string[];
  /** The job's columns whose empty cell may clear a stored value. */
  clearable: string[];
  advanced: boolean;
  onAdvancedChange: (advanced: boolean) => void;
  choices: ColumnChoices;
  onChoicesChange: (choices: ColumnChoices) => void;
  onCancel: () => void;
}) {
  const ignoredDates = ignoredValidityColumns(columns);
  const inFile = columns.map((c) => c.name);
  const byName = new Map(columns.map((c) => [c.name, c]));

  // The page widens (data-wide-content, import/layout.tsx) once the table needs more room than its
  // column gives, as the unit pages do, and stays wide for this file (the widened column then fits
  // it); a narrow file keeps the page at reading width.
  const scrollRef = useRef<HTMLDivElement>(null);
  const [wide, setWide] = useState(false);
  useGuardedEffect(
    () => {
      const box = scrollRef.current;
      const table = box?.firstElementChild as HTMLElement | null | undefined;
      if (!box || !table) return;
      const measure = () =>
        setWide((was) => was || table.scrollWidth > box.clientWidth + 1);
      measure();
      const observer = new ResizeObserver(measure);
      observer.observe(box);
      observer.observe(table);
      return () => observer.disconnect();
    },
    [preview.columnNames.length, advanced],
    "UploadFilePreview:measureWidth"
  );

  /** The line under one column's name. */
  const columnLine = (rawName: string) => {
    const name = rawName.trim();
    const column = byName.get(name);
    if (!column) return null;
    if (refused.includes(name)) {
      return (
        <span className="text-red-700" data-column-use="refused">
          refused
        </span>
      );
    }
    if (!column.imported) {
      // Not known to the import: never imported. Upload waits until the person ticks "OK to
      // ignore" here, so a column is never dropped without them seeing it (owner 2026-11-29).
      const acknowledged = choices[name] === "ignore";
      return (
        <span className="flex flex-col gap-0.5">
          <span className="flex items-center gap-1">
            <span className="text-amber-800">ignore</span>
            {ignoredDates.includes(name) && (
              <Popover>
                <PopoverTrigger asChild>
                  <button
                    type="button"
                    aria-label={`Why ${name} is ignored`}
                    data-ignored-date-warning={name}
                    className="text-amber-600 hover:text-amber-800"
                  >
                    <AlertTriangle className="h-3.5 w-3.5" />
                  </button>
                </PopoverTrigger>
                <PopoverContent
                  className="w-80 text-sm"
                  data-ignored-date-explanation=""
                >
                  This import takes its dates from the time frame chosen for the
                  job, so the file&apos;s {ignoredDates.join(" and ")}{" "}
                  {ignoredDates.length === 1 ? "is" : "are"} not used. To use
                  the dates in the file, start the import with a definition that
                  reads them (&quot;Source Dates&quot;).
                </PopoverContent>
              </Popover>
            )}
          </span>
          <label
            className={cn(
              "flex cursor-pointer items-center gap-1 rounded px-1",
              acknowledged
                ? "text-zinc-500"
                : "bg-amber-50 font-medium text-amber-900 ring-1 ring-amber-400"
            )}
          >
            <input
              type="checkbox"
              data-acknowledge-ignore={name}
              checked={acknowledged}
              onChange={(e) =>
                onChoicesChange({
                  ...choices,
                  [name]: e.target.checked ? "ignore" : "use",
                })
              }
            />
            OK to ignore
          </label>
        </span>
      );
    }
    const use = columnUse(column, choices);
    if (!advanced) {
      return (
        <span data-column-use={use}>{use === "ignore" ? "ignore" : "use"}</span>
      );
    }
    // Advanced asks two questions (owner 2026-11-29): is the column imported, and, for a column
    // whose empty cell may clear a stored value, what does an empty cell do. An identifier, a name
    // or a link is always imported and never cleared, so it has no switch.
    const canClear = columnUseOptions(name, clearable).includes("use_clears");
    if (!canClear) return <span data-column-use="use">use</span>;
    const imported = use !== "ignore";
    return (
      <span className="flex flex-col items-start gap-0.5">
        <Switch
          label={`Import ${name}`}
          name={`${name}:import`}
          value={imported ? "use" : "ignore"}
          options={[
            { value: "use", text: "use", meaning: MEANING.use },
            { value: "ignore", text: "ignore", meaning: MEANING.ignore },
          ]}
          onChange={(v) =>
            onChoicesChange(
              chooseColumnUse(
                choices,
                name,
                v === "ignore" ? "ignore" : "use",
                inFile
              )
            )
          }
        />
        {imported && (
          <span className="flex items-center gap-1">
            <span>empty</span>
            <Switch
              label={`What an empty cell in ${name} does`}
              name={`${name}:empty`}
              value={use === "use_clears" ? "clear" : "keep"}
              options={[
                { value: "keep", text: "keeps", meaning: MEANING.keep },
                {
                  value: "clear",
                  text: "clears",
                  meaning: MEANING.clear,
                  warn: true,
                },
              ]}
              onChange={(v) =>
                onChoicesChange(
                  chooseColumnUse(
                    choices,
                    name,
                    v === "clear" ? "use_clears" : "use",
                    inFile
                  )
                )
              }
            />
          </span>
        )}
      </span>
    );
  };

  /** A column whose values do not reach the import: greyed in the table. */
  const isIgnored = (rawName: string) => {
    const column = byName.get(rawName.trim());
    return !column || columnUse(column, choices) === "ignore";
  };

  return (
    <div
      className="space-y-3"
      data-upload-file-preview=""
      data-wide-content={wide ? "" : undefined}
    >
      <div className="flex items-start justify-between gap-3">
        <div className="flex items-center gap-2">
          <FileSpreadsheet className="h-5 w-5 text-blue-600" />
          <div>
            <p className="font-medium text-sm">{preview.fileName}</p>
            <p className="text-xs text-gray-500">
              {formatSize(preview.fileSize)}
              {preview.isExcel ? " (Excel)" : " (CSV)"}
              {" \u00b7 "}
              {preview.columnNames.length} columns
            </p>
          </div>
        </div>
        <div className="flex items-center gap-2">
          {/* The same switch as Change | Remove in the edit forms. */}
          <div
            role="radiogroup"
            aria-label="Simple or advanced"
            className="inline-flex rounded-md border border-zinc-200 bg-zinc-100 p-0.5 text-xs"
            data-upload-mode=""
          >
            {(
              [
                [false, "Simple"],
                [true, "Advanced"],
              ] as const
            ).map(([value, label]) => {
              const on = value === advanced;
              return (
                <button
                  key={label}
                  type="button"
                  role="radio"
                  aria-checked={on}
                  data-upload-mode-option={label.toLowerCase()}
                  onClick={() => !on && onAdvancedChange(value)}
                  className={cn(
                    "rounded px-2 py-0.5 text-zinc-600 transition-colors",
                    on && "bg-white font-medium text-zinc-900 shadow-sm",
                    !on && "hover:text-zinc-900"
                  )}
                >
                  {label}
                </button>
              );
            })}
          </div>
          <button
            onClick={onCancel}
            className="text-gray-400 hover:text-gray-600"
            aria-label="Choose another file"
          >
            <X className="h-4 w-4" />
          </button>
        </div>
      </div>

      <div ref={scrollRef} className="overflow-x-auto border rounded text-xs">
        <table className="min-w-full">
          <thead className="bg-gray-50">
            <tr>
              {preview.columnNames.map((col, i) => (
                <th
                  key={i}
                  data-column={col.trim()}
                  className={cn(
                    "px-2 pt-1 text-left font-medium whitespace-nowrap",
                    isIgnored(col) ? "text-gray-400" : "text-gray-700"
                  )}
                >
                  {col}
                </th>
              ))}
            </tr>
            <tr>
              {preview.columnNames.map((col, i) => (
                <th
                  key={i}
                  className="px-2 pb-1 text-left text-xs font-normal text-gray-500 whitespace-nowrap"
                >
                  {columnLine(col)}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {preview.sampleRows.map((row, ri) => (
              <tr key={ri} className="border-t">
                {row.map((cell, ci) => (
                  <td
                    key={ci}
                    className={cn(
                      "px-2 py-1 whitespace-nowrap max-w-[200px] truncate",
                      isIgnored(preview.columnNames[ci] ?? "")
                        ? "text-gray-400"
                        : "text-gray-700"
                    )}
                  >
                    {cell}
                  </td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="text-xs text-gray-500" data-preview-caption="">
        {preview.sampleRows.length > 0 &&
          `The first ${preview.sampleRows.length} ${preview.sampleRows.length === 1 ? "row" : "rows"} of the file. `}
        {advanced &&
          "Use or ignore: whether the column is imported. Empty keeps or clears: what an empty cell does to the value already stored."}
      </p>
    </div>
  );
}

function formatSize(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}
