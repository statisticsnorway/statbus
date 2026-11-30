"use client";

import React, { useState, useCallback, useRef } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { useRouter } from "next/navigation";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { FileSpreadsheet, Upload, X } from "lucide-react";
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
  jobMode,
  jobSourceColumns,
  refusedColumns,
  refusedColumnsMessage,
  uploadColumns,
} from "./upload-columns";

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
  // Simple (default) imports as the definition says. Advanced lets this job answer empty cells
  // otherwise; it opens by itself for a job that already answers otherwise than its definition.
  const [advanced, setAdvanced] = useState(
    job != null && definition != null && job.empty_cells !== definition.empty_cells
  );
  const router = useRouter();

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
    if (sendingRef.current) return;
    sendingRef.current = true;
    // Simple takes the definition's answer for empty cells; Advanced this job's.
    const jobEmptyCells = advanced ? emptyCells : definitionEmptyCells;

    setError(null);

    try {
      // dbmsxy: the job records which columns this file carries, and what its empty cells do,
      // before any row is sent; the import writes those columns and no others.
      const client = await getBrowserRestClient();
      const columns = uploadColumns(
        preview.columnNames,
        jobSourceColumns(job.definition_snapshot)
      );
      const { error: columnsError } = await client
        .from("import_job")
        .update({
          // The file's header, as the upload route compares it (route.ts): an ignored column is
          // kept in the upload table and never written (import.listed_raw_columns maps only the
          // definition's source columns).
          upload_columns: columns.map((c) => c.name),
          empty_cells: jobEmptyCells,
        })
        .eq("id", job.id);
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
    jobSlug,
    refreshRelevantCounts,
    emptyCells,
    advanced,
    definitionEmptyCells,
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
        <h3 className="font-medium mb-2">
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

        {state === "waiting_for_upload" && (
          <div className="mt-4">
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
                <div className="flex items-start justify-between">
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
                  </div>
                  <div className="flex items-center gap-2">
                    {/* dbmsxy: the same switch as Change | Remove in the edit forms. */}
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
                    <button
                      onClick={handleCancel}
                      className="text-gray-400 hover:text-gray-600"
                      aria-label="Choose another file"
                    >
                      <X className="h-4 w-4" />
                    </button>
                  </div>
                </div>

                {/* dbmsxy: the file's columns, each imported or ignored by this import. A column the
                    import refuses (2tsdqp, below) is named only in the refusal. */}
                {(() => {
                  const refused = refusedColumns(
                    preview.columnNames,
                    jobMode(job.definition_snapshot)
                  );
                  const columns = uploadColumns(
                    preview.columnNames,
                    jobSourceColumns(job.definition_snapshot)
                  ).filter((c) => !refused.includes(c.name));
                  const ignored = columns.filter((c) => !c.imported);
                  return (
                    <div
                      className="text-xs text-gray-700 space-y-1"
                      data-upload-columns=""
                    >
                      <p className="font-medium">
                        This file changes these columns, and no others:
                      </p>
                      <div className="flex flex-wrap gap-1">
                        {columns
                          .filter((c) => c.imported)
                          .map((c) => (
                            <span
                              key={c.name}
                              className="rounded bg-blue-100 px-1.5 py-0.5 text-blue-900"
                            >
                              {c.name}
                            </span>
                          ))}
                      </div>
                      {ignored.length > 0 && (
                        <p className="text-gray-500">
                          Ignored, not columns of this import:{" "}
                          {ignored.map((c) => c.name).join(", ")}
                        </p>
                      )}
                    </div>
                  );
                })()}

                {/* dbmsxy: what an empty cell does, for the whole job. Simple says the definition's
                    answer; Advanced lets this job answer otherwise (patch "Empty keeps", upsert
                    "Empty clears"). A column the file does not carry is untouched either way. */}
                {!advanced ? (
                  <p className="text-xs text-gray-500" data-empty-cells-simple="">
                    {definitionEmptyCells === "upsert"
                      ? "An empty cell clears the value already stored, as this import is set up."
                      : "An empty cell keeps the value already stored."}
                  </p>
                ) : (
                  <fieldset className="text-xs text-gray-700 space-y-1" data-empty-cells="">
                    <legend className="font-medium">An empty cell in a column of this file</legend>
                    <label className="flex items-center gap-2">
                      <input
                        type="radio"
                        name="empty-cells"
                        data-empty-cells-option="patch"
                        checked={emptyCells === "patch"}
                        onChange={() => setEmptyCells("patch")}
                      />
                      <span>
                        <span className="font-medium">Empty keeps</span>: keeps the value already stored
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
                        <span className="font-medium">Empty clears</span>: clears the value already stored
                      </span>
                    </label>
                    <p className="text-gray-500">
                      Columns the file does not have keep their values either way. To clear some
                      columns and keep others, leave the others out of the file.
                    </p>
                  </fieldset>
                )}

                {/* Sample data table */}
                {preview.sampleRows.length > 0 && (
                  <div className="overflow-x-auto max-h-40 border rounded text-xs">
                    <table className="min-w-full">
                      <thead className="bg-gray-50 sticky top-0">
                        <tr>
                          {preview.columnNames.map((col, i) => (
                            <th
                              key={i}
                              className="px-2 py-1 text-left font-medium text-gray-500 whitespace-nowrap"
                            >
                              {col}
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
                                className="px-2 py-1 text-gray-700 whitespace-nowrap max-w-[200px] truncate"
                              >
                                {cell}
                              </td>
                            ))}
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}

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
                      refusedColumns(preview.columnNames, jobMode(job.definition_snapshot)).length > 0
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
