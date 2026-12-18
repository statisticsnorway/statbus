"use client";

import { useState } from "react";
import { Check, ChevronDown, ChevronRight, Copy } from "lucide-react";
import { cn } from "@/lib/utils";
import { copyToClipboard } from "@/lib/copy-to-clipboard";

/**
 * A processing failure as stored once on the job: import_job.error = {"processing_failed": {...}}
 * (see COMMENT ON COLUMN public.import_job.error). Processing runs in batches; the batches before
 * the failing one stay imported, only the failing batch is undone. The rows get no copy: the data
 * page marks the rows of batch_seq from this.
 */
export type ProcessingFailure = {
  step: string | null;
  batch_seq: number;
  batch_count: number;
  first_row_id: number | null;
  last_row_id: number | null;
  imported_rows: number | null;
  message: string | null;
  sqlstate: string | null;
  detail: string | null;
  context: string | null;
};

/** The processing failure in a job's error, or null when the job did not fail in processing. */
export function parseProcessingFailure(
  error: string | null | undefined
): ProcessingFailure | null {
  if (!error) return null;
  try {
    const parsed = JSON.parse(error) as { processing_failed?: ProcessingFailure };
    return parsed?.processing_failed ?? null;
  } catch {
    return null;
  }
}

const rowRange = (from: number, to: number) =>
  from === to ? `row ${from}` : `rows ${from}-${to}`;

/**
 * The plain message for a processing failure: where it stopped, what was imported and what was not,
 * and that it is a StatBus fault to report. The one place to change its wording. It claims only the
 * fault: the file may have other problems too. The details below it are shown as the database gave
 * them and may hold the file's own values (PostgreSQL error details can quote the failing row); the
 * page says nothing about their sensitivity, people review them themselves before sending.
 */
export function processingFailureMessage(
  f: ProcessingFailure,
  totalRows?: number | null
): string {
  const where =
    f.first_row_id != null && f.last_row_id != null
      ? ` (${rowRange(f.first_row_id, f.last_row_id)})`
      : "";
  const step = f.step ? `, at the ${f.step} step` : "";
  const stopped = `Processing stopped in batch ${f.batch_seq} of ${f.batch_count}${where}${step}.`;
  let outcome = "";
  if (f.first_row_id != null) {
    const notImported =
      totalRows != null && totalRows >= f.first_row_id
        ? rowRange(f.first_row_id, totalRows)
        : `rows ${f.first_row_id} onward`;
    outcome =
      f.first_row_id > 1
        ? ` ${rowRange(1, f.first_row_id - 1).replace(/^r/, "R")} were imported; ${notImported} were not.`
        : " Nothing was imported.";
  }
  return `${stopped}${outcome} This is a fault in StatBus: please report it with the details below.`;
}

/**
 * The message of a processing failure, with its details behind a toggle and a copy button. The
 * details (database message, SQLSTATE, detail, context) and the copied error are shown as the
 * database gave them, unredacted: they may hold the file's own values.
 */
export function ProcessingFailureDisplay({
  failure,
  error,
  totalRows,
  className,
}: {
  failure: ProcessingFailure;
  /** The job's error as stored, copied whole by the copy button. */
  error: string;
  totalRows?: number | null;
  className?: string;
}) {
  const [open, setOpen] = useState(false);
  const [copied, setCopied] = useState(false);
  const details: [string, string | number | null][] = [
    ["Step", failure.step],
    ["Batch", `${failure.batch_seq} of ${failure.batch_count}`],
    [
      "Rows in the batch",
      failure.first_row_id != null && failure.last_row_id != null
        ? `${failure.first_row_id}-${failure.last_row_id}`
        : null,
    ],
    ["Rows imported before it", failure.imported_rows],
    ["Database message", failure.message],
    ["SQLSTATE", failure.sqlstate],
    ["Detail", failure.detail],
  ];
  const copy = async () => {
    const ok = await copyToClipboard(
      JSON.stringify(JSON.parse(error), null, 2)
    );
    setCopied(ok);
    setTimeout(() => setCopied(false), 2000);
  };
  return (
    <div className={cn("space-y-2", className)} data-processing-failed>
      <p className="font-medium text-red-800">
        {processingFailureMessage(failure, totalRows)}
      </p>
      <button
        type="button"
        onClick={() => setOpen(!open)}
        className="flex items-center gap-1 text-sm font-medium text-red-700 hover:text-red-900"
        aria-expanded={open}
      >
        {open ? (
          <ChevronDown className="h-4 w-4" />
        ) : (
          <ChevronRight className="h-4 w-4" />
        )}
        Details
      </button>
      {open && (
        <div
          className="space-y-2 rounded-md border border-red-200 bg-white p-3"
          data-processing-failed-details
        >
          <div className="flex justify-end">
            <button
              type="button"
              onClick={copy}
              className="flex items-center gap-1 rounded px-2 py-1 text-xs text-red-700 hover:bg-red-100"
            >
              {copied ? (
                <Check className="h-4 w-4 text-green-600" />
              ) : (
                <Copy className="h-4 w-4" />
              )}
              {copied ? "Copied" : "Copy details"}
            </button>
          </div>
          <dl className="grid grid-cols-[max-content_1fr] gap-x-4 gap-y-1 text-sm">
            {details
              .filter(([, v]) => v != null && v !== "")
              .map(([k, v]) => (
                <div key={k} className="contents">
                  <dt className="text-gray-500">{k}</dt>
                  <dd className="break-words text-gray-900">{v}</dd>
                </div>
              ))}
          </dl>
          {failure.context && (
            <div>
              <div className="text-sm text-gray-500">Context</div>
              <pre className="max-h-48 overflow-auto whitespace-pre-wrap break-words rounded bg-gray-50 p-2 text-xs text-gray-700">
                {failure.context}
              </pre>
            </div>
          )}
        </div>
      )}
    </div>
  );
}
