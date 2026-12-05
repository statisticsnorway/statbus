"use client";

import { dateFormatChoices, dateFormatLabel, startsInAdvanced } from "@/lib/import-date-format";
import React, { useState, useCallback, useRef } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { useRouter } from "next/navigation";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { AlertTriangle, FileSpreadsheet, Upload, X } from "lucide-react";
import { Progress } from "@/components/ui/progress";
import { Enums, Tables } from "@/lib/database.types";
import {
  inspectFile,
  convertExcelToCsvBlob,
  type FilePreview,
} from "@/lib/excel-to-csv";
import { statbusConfig } from "@/lib/statbus-config";
import { describeError } from "@/lib/error-format";
import { getBrowserRestClient } from "@/context/RestClientStore";
import { cn } from "@/lib/utils";
import {
  emptyValuesLine,
  unitsLine,
  fileDatesMessage,
  headerNames,
  jobMode,
  jobPeriodLine,
  previewTableColumns,
  refusedColumns,
  refusedColumnsMessage,
  unknownColumnsMessage,
  uploadColumnsView,
  type JobPeriod,
  type PreviewColumn,
} from "./upload-columns";
import { useTimeFrame } from "@/atoms/app-derived";
import { useDetailsPageData } from "@/atoms/edits";
import { summarizeJob } from "@/lib/import-job-summary";

type ImportJob = Tables<"import_job">;

interface ImportJobUploadProps {
  jobSlug: string;
  nextPage: string;
  refreshRelevantCounts: () => Promise<void>;
  job: ImportJob | null;
  definition: Tables<"import_definition"> | null;
}

type UploadPhase =
  | "idle"
  | "inspecting"
  | "previewing"
  | "converting"
  | "uploading";


export function ImportJobUpload({
  jobSlug,
  nextPage,
  refreshRelevantCounts,
  job,
  definition,
}: ImportJobUploadProps) {
  const [file, setFile] = useState<File | null>(null);
  const [preview, setPreview] = useState<FilePreview | null>(null);
  const [phase, setPhase] = useState<UploadPhase>("idle");
  const [error, setError] = useState<string | null>(null);
  const [uploadProgress, setUploadProgress] = useState(0);
  // The definition's answer (import_definition.empty_cells), which Simple imports with.
  const definitionEmptyCells: Enums<"import_empty_cells"> = definition?.empty_cells ?? "patch";
  // dbmsxy: what an empty cell in an imported column does to the stored value, for the whole job:
  // patch ("Empty keeps") or upsert ("Empty clears"). The job's answer is the start: its own, or
  // its definition's (import_definition.empty_cells), set when the job was created.
  const [emptyCells, setEmptyCells] = useState<Enums<"import_empty_cells">>(
    job?.empty_cells ?? definitionEmptyCells
  );
  // vtz970: the one form every date in the file is written in (public.import_date_format), for the
  // whole job; a date in another form fails the job. Simple imports with the definition's and says
  // it in a line; Advanced lets this job choose another (tvmtk4). Starts at the job's.
  const definitionDateFormat: Enums<"import_date_format"> = definition?.date_format ?? "YYYY-MM-DD";
  const [dateFormat, setDateFormat] = useState<Enums<"import_date_format">>(
    job?.date_format ?? definitionDateFormat
  );
  // The definition's answer to which units a job may touch (import_definition.strategy), which Simple
  // imports with; Advanced lets this job choose (owner 2026-12-02 13:44): Create and update
  // (insert_or_update) or Update only (update_only), before the file's header is checked against it.
  const definitionStrategy: Enums<"import_strategy"> = definition?.strategy ?? "insert_or_update";
  const [strategy, setStrategy] = useState<Enums<"import_strategy">>(job?.strategy ?? definitionStrategy);
  // Simple (default) imports as the definition says. Advanced lets this job answer otherwise; it opens
  // by itself for a job that already answers otherwise than its definition.
  const [advanced, setAdvanced] = useState(startsInAdvanced(job, definition));
  // dbmsxy (owner 2026-11-30 06:33): columns the definition does not know are confirmed, never dropped
  // silently; Upload waits until the person ticks "Upload without them".
  const [unknownConfirmed, setUnknownConfirmed] = useState(false);
  // dbmsxy: the database's answer for each column of the file (public.import_job_preview_columns).
  const [previewColumns, setPreviewColumns] = useState<PreviewColumn[] | null>(null);
  // Where this import places its data, as the page's header names it (ImportJobDetails).
  const { timeFrames } = useTimeFrame();
  const { dataSources } = useDetailsPageData();
  const summary = job ? summarizeJob(job, timeFrames, dataSources) : null;
  const jobPeriod: JobPeriod | null =
    job && summary?.period
      ? { frame: job.time_frame_ident ? summary.timeFrame : null, period: summary.period }
      : null;
  // The definition of the same kind that takes its dates from the file, named when the file's own
  // dates are not read (owner 2026-12-01 17:21).
  const [sourceDatesDefinition, setSourceDatesDefinition] = useState<string | null>(null);
  const definitionMode = definition?.mode ?? null;
  // An identifier correction (public.import_mode identifier_correction) changes only identifiers of
  // units that exist: it has no choice of units, and an empty new value is its own question.
  const correctsIdentifiers = definitionMode === "identifier_correction";
  useGuardedEffect(
    () => {
      setSourceDatesDefinition(null);
      if (definitionMode == null) return;
      let cancelled = false;
      (async () => {
        const client = await getBrowserRestClient();
        const { data } = await client
          .from("import_definition")
          .select("name")
          .eq("mode", definitionMode)
          .eq("valid_time_from", "source_columns")
          .eq("enabled", true)
          .eq("valid", true)
          .order("name")
          .limit(1);
        if (!cancelled) setSourceDatesDefinition(data?.[0]?.name ?? null);
      })();
      return () => {
        cancelled = true;
      };
    },
    [definitionMode],
    "ImportJobUpload:sourceDatesDefinition"
  );
  const router = useRouter();
  const jobId = job?.id ?? null;
  const headerKey = preview ? JSON.stringify(headerNames(preview.columnNames)) : null;

  useGuardedEffect(
    () => {
      setPreviewColumns(null);
      if (jobId == null || headerKey == null) return;
      let cancelled = false;
      (async () => {
        const client = await getBrowserRestClient();
        const { data, error: previewError } = await client.rpc("import_job_preview_columns", {
          p_job_id: jobId,
          p_column_names: JSON.parse(headerKey) as string[],
        });
        if (cancelled) return;
        if (previewError) {
          setError(`Could not read what this import does with the file's columns: ${previewError.message}`);
          return;
        }
        setPreviewColumns(data as unknown as PreviewColumn[]);
      })();
      return () => {
        cancelled = true;
      };
    },
    [jobId, headerKey],
    "ImportJobUpload:previewColumns"
  );

  useGuardedEffect(
    () => {
      const handleFinishedJob = async () => {
        if (job?.state === "finished") {
          if (statbusConfig.debug) {
            console.log(
              `ImportJobUpload: Job ${job.slug} finished. Refreshing counts and base data before navigating to ${nextPage}.`
            );
          }
          await refreshRelevantCounts();
          router.push(nextPage);
        }
      };

      handleFinishedJob();
    },
    [job?.state, job?.slug, nextPage, router, refreshRelevantCounts],
    "ImportJobUpload:handleFinishedJob"
  );

  const handleFileSelect = useCallback(async (selectedFile: File) => {
    setFile(selectedFile);
    setError(null);
    setUnknownConfirmed(false);
    setPhase("inspecting");

    try {
      const filePreview = await inspectFile(selectedFile);
      setPreview(filePreview);
      setPhase("previewing");
    } catch (err) {
      setError(`Error reading file: ${describeError(err)}`);
      setPhase("idle");
      setFile(null);
    }
  }, []);

  // x9v924: one press sends the file once. The phase change disables the button only from the next
  // render, so a second click event in the same tick sent the file again; the ref is set at once.
  const sendingRef = useRef(false);

  const handleConfirmUpload = useCallback(async () => {
    if (!file || !job || !preview) return;
    if (refusedColumns(preview.columnNames, jobMode(job.definition_snapshot)).length > 0) return;
    if (!previewColumns) return;
    const hasUnknown = previewColumns.some((c) => c.use === "unknown");
    if (hasUnknown && !unknownConfirmed) return;
    if (sendingRef.current) return;
    sendingRef.current = true;
    // Simple takes the definition's answers; Advanced this job's.
    const jobEmptyCells = advanced ? emptyCells : definitionEmptyCells;
    const jobStrategy = advanced ? strategy : definitionStrategy;
    const jobDateFormat = advanced ? dateFormat : definitionDateFormat;

    setError(null);

    try {
      // dbmsxy: the job records what its empty cells do and which columns this file carries, each
      // with what the job does with it (public.import_job_column), before any row is sent; the
      // import writes the used columns and no others.
      const client = await getBrowserRestClient();
      const { error: emptyCellsError } = await client
        .from("import_job")
        .update({ empty_cells: jobEmptyCells, strategy: jobStrategy, date_format: jobDateFormat })
        .eq("id", job.id);
      if (emptyCellsError) {
        throw new Error(
          `Could not record which units the job may touch, what empty cells do and how dates are written: ${emptyCellsError.message}`
        );
      }
      const { error: columnsError } = await client.rpc(
        "import_job_accept_upload_columns",
        {
          p_job_id: job.id,
          p_column_names: headerNames(preview.columnNames),
        }
      );
      if (columnsError) {
        throw new Error(
          `Could not record the file's columns: ${columnsError.message}`
        );
      }

      let uploadFile: File | Blob = file;
      let uploadFileName = file.name;

      // Convert Excel to CSV client-side, reusing cached arrayBuffer from inspectFile
      if (preview.isExcel) {
        setPhase("converting");
        const csvBlob = await convertExcelToCsvBlob(
          preview.arrayBuffer ?? file
        );
        uploadFile = csvBlob;
        uploadFileName = file.name.replace(/\.xlsx?$/i, ".csv");
      }

      setPhase("uploading");
      setUploadProgress(0);

      const formData = new FormData();
      formData.append("file", uploadFile, uploadFileName);
      formData.append("jobSlug", jobSlug);

      const xhr = new XMLHttpRequest();

      xhr.upload.onprogress = (event) => {
        if (event.lengthComputable) {
          const progress = Math.round((event.loaded / event.total) * 100);
          setUploadProgress(progress);
        }
      };

      const uploadPromise = new Promise<void>((resolve, reject) => {
        xhr.onload = () => {
          if (xhr.status >= 200 && xhr.status < 300) {
            resolve();
          } else {
            try {
              const errorData = JSON.parse(xhr.responseText);
              reject(new Error(errorData.message || "Upload failed"));
            } catch {
              reject(new Error(`Upload failed with status ${xhr.status}`));
            }
          }
        };

        xhr.onerror = () => {
          reject(new Error("Network error during upload"));
        };
      });

      xhr.open("POST", "/api/import/upload");
      xhr.send(formData);

      await uploadPromise;
      await refreshRelevantCounts();
    } catch (err) {
      setError(`Error uploading file: ${describeError(err)}`);
      setPhase("previewing");
      setUploadProgress(0);
    } finally {
      sendingRef.current = false;
    }
  }, [
    file,
    job,
    preview,
    previewColumns,
    jobSlug,
    refreshRelevantCounts,
    emptyCells,
    dateFormat,
    definitionDateFormat,
    advanced,
    definitionEmptyCells,
    strategy,
    definitionStrategy,
    unknownConfirmed,
  ]);

  const handleCancel = useCallback(() => {
    setFile(null);
    setPreview(null);
    setPhase("idle");
    setError(null);
    setUploadProgress(0);
  }, []);

  const handleFileChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    if (e.target.files && e.target.files.length > 0) {
      handleFileSelect(e.target.files[0]);
    }
  };

  if (!job) {
    return <Spinner message="Waiting for import job data..." />;
  }

  const allowUpload = job.state === "waiting_for_upload";
  const { state, import_completed_pct } = job;

  const statusText: { [key: string]: string } = {
    waiting_for_upload: "Waiting for file upload",
    upload_completed: "Upload complete, preparing data...",
    preparing_data: `Preparing data (${Math.round(import_completed_pct ?? 0)}%)`,
    analysing_data: `Analyzing data (${Math.round(import_completed_pct ?? 0)}%)`,
    waiting_for_review: "Awaiting Review",
    approved: "Approved, Queued for Processing",
    processing_data: `Processing data (${Math.round(import_completed_pct ?? 0)}%)`,
    finished: "Import finished successfully",
    rejected: "Import failed",
  };

  const formatSize = (bytes: number) => {
    if (bytes < 1024) return `${bytes} B`;
    if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
    return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  };

  return (
    <div className="space-y-4">
      <div className="border rounded-md p-4">
        {/* dbmsxy (owner 2026-11-30 06:29): Simple | Advanced stands on the title line, so the ✕ beside
            the file below reads as choosing another file. */}
        <div className="mb-2 flex items-center justify-between gap-3">
          <h3 className="font-medium">
            Status:{" "}
            <span
              className={
                state === "finished"
                  ? "text-green-600"
                  : state === "rejected"
                    ? "text-red-600"
                    : ""
              }
            >
              {statusText[state ?? ""] || state}
            </span>
          </h3>
          {phase === "previewing" && preview && (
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
                    onClick={() => !on && setAdvanced(value)}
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
          )}
        </div>

        {state === "waiting_for_upload" && (
          <div className="mt-4">
            {correctsIdentifiers && (
              <p className="mb-3 text-sm text-gray-700" data-identifier-correction-hint="">
                Upload the identifier mismatch file of a failed job (its Download, Identifier
                mismatches). On each line, write the right value in the empty identifier column: the
                stored value when the failed file was wrong, the file&apos;s value when the stored one
                is wrong. When the stored value changes, write why in notes: it is added to the
                unit&apos;s notes. A line left empty changes nothing. To remove an identifier, leave its
                column empty and choose Empty clears under Advanced. When this job has finished, click
                Apply corrections to job … on its page: the failed job&apos;s rows run again in a new
                job, with the right values written in.
              </p>
            )}
            {phase === "idle" && (
              <div className="border-2 border-dashed border-gray-300 rounded-md p-4 text-center">
                <input
                  type="file"
                  id="file-upload"
                  accept=".csv,.xlsx"
                  onChange={handleFileChange}
                  className="hidden"
                />
                <label
                  htmlFor="file-upload"
                  className="cursor-pointer flex flex-col items-center justify-center"
                >
                  <Upload className="h-8 w-8 text-gray-400 mb-2" />
                  <span className="text-sm font-medium text-gray-700">
                    Click to select a CSV or Excel file
                  </span>
                </label>
              </div>
            )}

            {phase === "inspecting" && (
              <div className="flex items-center gap-2 text-sm text-gray-600">
                <Spinner />
                <span>Reading file...</span>
              </div>
            )}

            {phase === "previewing" && preview && (
              <div className="space-y-3">
                <div className="flex items-center gap-2">
                  <FileSpreadsheet className="h-5 w-5 text-blue-600" />
                  <div>
                    <p className="font-medium text-sm">{preview.fileName}</p>
                    <p className="text-xs text-gray-500">
                      {formatSize(preview.fileSize)}
                      {preview.isExcel ? " (Excel)" : " (CSV)"}
                      {" \u00b7 "}~{preview.rowCount.toLocaleString()} rows
                      {" \u00b7 "}
                      {preview.columnNames.length} columns
                    </p>
                  </div>
                  <button
                    onClick={handleCancel}
                    className="ml-1 self-start text-gray-400 hover:text-gray-600"
                    aria-label="Choose another file"
                    title="Choose another file"
                  >
                    <X className="h-4 w-4" />
                  </button>
                </div>

                {/* dbmsxy: the file's columns: those this import writes; those its definition skips on
                    purpose (import_mapping.is_ignored), shown calmly; and those it does not know, one
                    warning the person confirms (owner 2026-11-30 06:33). A column the import refuses
                    (2tsdqp, below) is named only in the refusal. */}
                {previewColumns ? (() => {
                  const refused = refusedColumns(preview.columnNames, jobMode(job.definition_snapshot));
                  const view = uploadColumnsView(previewColumns, refused);
                  return (
                    <div className="text-xs text-gray-700 space-y-2" data-upload-columns="">
                      {jobPeriod && (
                        <p className="text-gray-600" data-upload-job-period="">
                          {jobPeriodLine(jobPeriod)}
                        </p>
                      )}
                      <div className="space-y-1">
                        <p className="font-medium">This file changes <em>only</em> these columns:</p>
                        <div className="flex flex-wrap gap-1">
                          {view.used.map((name) => (
                            <span key={name} className="rounded bg-blue-100 px-1.5 py-0.5 text-blue-900">
                              {name}
                            </span>
                          ))}
                        </div>
                      </div>
                      {view.ignored.length > 0 && (
                        <p className="text-gray-500" data-upload-columns-skipped="">
                          Not imported, as this import is set up: {view.ignored.join(", ")}
                        </p>
                      )}
                      {view.unknown.length > 0 && (
                        <div
                          className="rounded border border-amber-300 bg-amber-50 px-3 py-2 text-amber-900 space-y-1"
                          data-upload-columns-unknown={view.unknown.map((c) => c.name).join(",")}
                        >
                          <p className="flex items-start gap-1.5 font-medium">
                            <AlertTriangle className="mt-0.5 h-3.5 w-3.5 shrink-0" />
                            <span>{unknownColumnsMessage(view.unknown)}</span>
                          </p>
                          {view.fileDates.length > 0 && jobPeriod && (
                            <p className="pl-5" data-upload-file-dates={view.fileDates.join(",")}>
                              {fileDatesMessage(view.fileDates, jobPeriod, sourceDatesDefinition)}
                            </p>
                          )}
                          <label className="flex items-center gap-2 pl-5">
                            <input
                              type="checkbox"
                              checked={unknownConfirmed}
                              onChange={(e) => setUnknownConfirmed(e.target.checked)}
                              data-upload-without-unknown=""
                            />
                            Upload without them
                          </label>
                        </div>
                      )}
                    </div>
                  );
                })() : (
                  <div className="flex items-center gap-2 text-xs text-gray-600">
                    <Spinner />
                    <span>Reading what this import does with the file&apos;s columns...</span>
                  </div>
                )}

                {/* dbmsxy: what an empty value does, for the whole job. Simple says the definition's
                    answer; Advanced lets this job answer otherwise (patch "Empty keeps", upsert
                    "Empty clears"). A column the file does not carry is untouched either way. */}
                {/* Which units this job may touch (public.import_job.strategy): Simple states the
                    definition's; Advanced chooses, before the header is checked against it. */}
                {correctsIdentifiers ? (
                  <p className="text-xs text-gray-500" data-units-simple="">
                    Changes only identifiers of units that exist.
                  </p>
                ) : !advanced ? (
                  <p className="text-xs text-gray-500" data-units-simple="">
                    {unitsLine(definitionStrategy)}
                  </p>
                ) : (
                  <fieldset className="text-xs text-gray-700 space-y-1" data-units="">
                    <legend className="font-medium">Units this file may touch</legend>
                    <label className="flex items-center gap-2">
                      <input
                        type="radio"
                        name="units"
                        data-units-option="insert_or_update"
                        checked={strategy !== "update_only"}
                        onChange={() => setStrategy("insert_or_update")}
                      />
                      <span>
                        <span className="font-medium">Create and update</span>: adds units the register
                        lacks and updates the others; a new unit needs its name
                      </span>
                    </label>
                    <label className="flex items-center gap-2">
                      <input
                        type="radio"
                        name="units"
                        data-units-option="update_only"
                        checked={strategy === "update_only"}
                        onChange={() => setStrategy("update_only")}
                      />
                      <span>
                        <span className="font-medium">Update only</span>: changes only units that exist;
                        the file needs their identifier, and only its columns change
                      </span>
                    </label>
                  </fieldset>
                )}

                {!advanced ? (
                  <p className="text-xs text-gray-500" data-empty-cells-simple="">
                    {emptyValuesLine(definitionEmptyCells, correctsIdentifiers)}
                  </p>
                ) : (
                  <fieldset className="text-xs text-gray-700 space-y-1" data-empty-cells="">
                    <legend className="font-medium">Empty values in this file</legend>
                    <label className="flex items-center gap-2">
                      <input
                        type="radio"
                        name="empty-cells"
                        data-empty-cells-option="patch"
                        checked={emptyCells === "patch"}
                        onChange={() => setEmptyCells("patch")}
                      />
                      <span>
                        <span className="font-medium">Empty keeps</span>:{" "}
                        {correctsIdentifiers
                          ? "an empty new value is an error, to fix and upload again"
                          : "empty values change nothing"}
                      </span>
                    </label>
                    <label className="flex items-center gap-2">
                      <input
                        type="radio"
                        name="empty-cells"
                        data-empty-cells-option="upsert"
                        checked={emptyCells === "upsert"}
                        onChange={() => setEmptyCells("upsert")}
                      />
                      <span>
                        <span className="font-medium">Empty clears</span>:{" "}
                        {correctsIdentifiers
                          ? "an empty new value removes the identifier"
                          : "empty values clear the stored value"}
                      </span>
                    </label>
                    {!correctsIdentifiers && (
                      <p className="text-gray-500">
                        Columns the file does not have keep their values either way. To clear some
                        columns and keep others, leave the others out of the file.
                      </p>
                    )}
                  </fieldset>
                )}

                {/* vtz970, tvmtk4: the form of every date in the file, for the whole job
                    (public.import_date_format). Simple says the definition's; Advanced chooses. */}
                {!advanced ? (
                  <p className="text-xs text-gray-500" data-date-format-simple="">
                    Dates are written {dateFormatLabel(definitionDateFormat)}.
                  </p>
                ) : (
                  <label className="flex items-center gap-2 text-xs text-gray-700" data-date-format="">
                    <span className="font-medium">Dates in this file are written as</span>
                    <select
                      className="border rounded px-1 py-0.5"
                      value={dateFormat}
                      onChange={(e) => setDateFormat(e.target.value as Enums<"import_date_format">)}
                    >
                      {dateFormatChoices.map((format) => (
                        <option key={format} value={format} data-date-format-option={format}>
                          {dateFormatLabel(format)}
                        </option>
                      ))}
                    </select>
                  </label>
                )}

                {/* Sample data table: a column the import does not take is amber, as the warning
                    names it; ticking "Upload without them" takes those columns out of the preview. */}
                {preview.sampleRows.length > 0 && (() => {
                  const notTaken = previewColumns
                    ? uploadColumnsView(previewColumns, refusedColumns(preview.columnNames, jobMode(job.definition_snapshot))).unknown.map((c) => c.name)
                    : [];
                  const columns = previewTableColumns(preview.columnNames, notTaken, unknownConfirmed);
                  return (
                  <div className="overflow-x-auto max-h-40 border rounded text-xs">
                    <table className="min-w-full" data-upload-preview-columns={columns.map((c) => c.name.trim()).join(",")}>
                      <thead className="bg-gray-50 sticky top-0">
                        <tr>
                          {columns.map((col) => (
                            <th
                              key={col.index}
                              data-not-taken={col.notTaken ? "" : undefined}
                              className={cn(
                                "px-2 py-1 text-left font-medium whitespace-nowrap",
                                col.notTaken ? "bg-amber-100 text-amber-900" : "text-gray-500"
                              )}
                            >
                              {col.name}
                            </th>
                          ))}
                        </tr>
                      </thead>
                      <tbody>
                        {preview.sampleRows.map((row, ri) => (
                          <tr key={ri} className="border-t">
                            {columns.map((col) => (
                              <td
                                key={col.index}
                                className={cn(
                                  "px-2 py-1 whitespace-nowrap max-w-[200px] truncate",
                                  col.notTaken ? "bg-amber-50 text-amber-900" : "text-gray-700"
                                )}
                              >
                                {row[col.index]}
                              </td>
                            ))}
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                  );
                })()}

                {preview.isExcel && (
                  <p className="text-xs text-blue-600">
                    Excel file will be converted to CSV before upload.
                  </p>
                )}

                {/* 2tsdqp: columns an establishment of a legal unit cannot hold refuse the upload. */}
                {refusedColumns(preview.columnNames, jobMode(job.definition_snapshot)).length > 0 && (
                  <div
                    className="bg-red-50 border border-red-200 text-red-700 px-3 py-2 rounded text-sm"
                    data-refused-columns={refusedColumns(preview.columnNames, jobMode(job.definition_snapshot)).join(",")}
                  >
                    {refusedColumnsMessage(
                      refusedColumns(preview.columnNames, jobMode(job.definition_snapshot))
                    )}
                  </div>
                )}

                <div className="flex gap-2">
                  <Button
                    onClick={handleConfirmUpload}
                    className="flex-1"
                    disabled={
                      refusedColumns(preview.columnNames, jobMode(job.definition_snapshot)).length > 0 ||
                      !previewColumns ||
                      (!unknownConfirmed && previewColumns.some((c) => c.use === "unknown"))
                    }
                  >
                    <Upload className="mr-2 h-4 w-4" />
                    Upload {preview.isExcel ? "(Convert & Upload)" : ""}
                  </Button>
                  <Button variant="outline" onClick={handleCancel}>
                    Cancel
                  </Button>
                </div>
              </div>
            )}

            {phase === "converting" && (
              <div className="space-y-2">
                <div className="flex items-center text-blue-600 text-sm">
                  <FileSpreadsheet className="mr-2 h-4 w-4" />
                  <span>Converting Excel to CSV...</span>
                </div>
                <Progress className="h-2" />
              </div>
            )}

            {phase === "uploading" && (
              <div className="space-y-2">
                <div className="flex items-center text-blue-600 text-sm">
                  <Upload className="mr-2 h-4 w-4" />
                  <span>
                    Uploading {file?.name}... ({uploadProgress}%)
                  </span>
                </div>
                <Progress value={uploadProgress} className="h-2" />
              </div>
            )}
          </div>
        )}

        {[
          "upload_completed",
          "preparing_data",
          "analysing_data",
          "processing_data",
        ].includes(state ?? "") && (
          <div className="mt-2 space-y-2">
            <Progress value={import_completed_pct ?? 0} className="h-2" />
            <a
              href={`/import/jobs/${job.slug}/data`}
              className="text-sm text-blue-600 hover:text-blue-800 hover:underline"
            >
              View Data →
            </a>
          </div>
        )}

        {state === "waiting_for_review" && job?.slug && (
          <div className="mt-4">
            <Button
              asChild
              className="bg-blue-600 hover:bg-blue-700 text-white"
            >
              <a href={`/import/jobs/${job.slug}/data`}>Review Data</a>
            </Button>
          </div>
        )}
      </div>

      {allowUpload && phase === "idle" && !job.time_frame_ident && (
        <div className="border rounded-md p-4">
          <div className="text-sm text-gray-700 space-y-2">
            <p className="font-medium">
              This import requires valid_from and valid_to date columns in ISO
              format (YYYY-MM-DD).
            </p>
          </div>
        </div>
      )}

      {error && (
        <div className="bg-red-50 border border-red-200 text-red-700 px-4 py-3 rounded">
          {error}
        </div>
      )}

      {job.state === "finished" && (
        <Button onClick={() => router.push(nextPage)} className="w-full mt-4">
          Continue to Next Step
        </Button>
      )}
    </div>
  );
}
