"use client";

import React, { useState, useCallback, useRef } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { useRouter } from "next/navigation";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { FileSpreadsheet, Upload, X } from "lucide-react";
import { Progress } from "@/components/ui/progress";
import { Tables } from "@/lib/database.types";
import {
  inspectFile,
  convertExcelToCsvBlob,
  type FilePreview,
} from "@/lib/excel-to-csv";
import { statbusConfig } from "@/lib/statbus-config";
import { describeError } from "@/lib/error-format";
import { getBrowserRestClient } from "@/context/RestClientStore";
import {
  choicesAreAdvanced,
  choicesFromJob,
  columnAnswer,
  jobMode,
  jobSourceColumns,
  refusedColumns,
  refusedColumnsMessage,
  unacknowledgedColumns,
  uploadColumns,
  type ColumnChoices,
} from "./upload-columns";
import { UploadFilePreview } from "./upload-file-preview";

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
  // dbmsxy (owner 2026-11-29): what the import does with each column of the file: use, use with
  // empty cells clearing, or ignore (upload-columns.ts columnUse). The job's own answer (set when it
  // was created, e.g. from the command palette, or copied by a clone) is the start.
  const [choices, setChoices] = useState<ColumnChoices>({});
  // Simple (default) imports as today: each known column is used and an empty cell keeps the
  // stored value. Advanced lets the clearable columns clear or be ignored; it opens by itself for a
  // job that already answers otherwise.
  const [advanced, setAdvanced] = useState(
    (job?.empty_cells ?? "keep") !== "keep" ||
      (job?.ignored_columns?.length ?? 0) > 0
  );
  // The job's columns whose empty cell may clear a stored value (public.clearable_columns).
  const [clearable, setClearable] = useState<string[]>([]);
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

  const handleFileSelect = useCallback(
    async (selectedFile: File) => {
      setFile(selectedFile);
      setError(null);
      setPhase("inspecting");

      try {
        const filePreview = await inspectFile(selectedFile);
        if (job) {
          const client = await getBrowserRestClient();
          const { data } = await client
            .from("import_job")
            .select("clearable_columns")
            .eq("id", job.id)
            .single();
          const canClear =
            (data as { clearable_columns?: string[] } | null)
              ?.clearable_columns ?? [];
          setClearable(canClear);
          const fromJob = choicesFromJob(
            job,
            uploadColumns(
              filePreview.columnNames,
              jobSourceColumns(job.definition_snapshot)
            ),
            canClear
          );
          setChoices(fromJob);
          if (choicesAreAdvanced(fromJob)) setAdvanced(true);
        }
        setPreview(filePreview);
        setPhase("previewing");
      } catch (err) {
        setError(`Error reading file: ${describeError(err)}`);
        setPhase("idle");
        setFile(null);
      }
    },
    [job]
  );

  // x9v924: one press sends the file once. The phase change disables the button only from the next
  // render, so a second click event in the same tick sent the file again; the ref is set at once.
  const sendingRef = useRef(false);

  const handleConfirmUpload = useCallback(async () => {
    if (!file || !job || !preview) return;
    if (
      refusedColumns(preview.columnNames, jobMode(job.definition_snapshot))
        .length > 0
    )
      return;
    if (sendingRef.current) return;
    sendingRef.current = true;

    setError(null);

    try {
      // dbmsxy: the job records which columns this file carries, and what its empty cells do,
      // before any row is sent; the import writes those columns and no others.
      const client = await getBrowserRestClient();
      const columns = uploadColumns(
        preview.columnNames,
        jobSourceColumns(job.definition_snapshot)
      );
      // The job's answer for its columns: which it ignores, and what an empty cell does. Simple
      // uses every known column and keeps stored values; a column the import does not know is
      // never imported either way.
      const answer = columnAnswer(columns, advanced ? choices : {});
      const { error: columnsError } = await client
        .from("import_job")
        .update({
          // The file's header, as the upload route compares it (route.ts): an ignored column is
          // kept in the upload table and never written (import.listed_raw_columns maps only the
          // definition's source columns).
          upload_columns: columns.map((c) => c.name),
          ...answer,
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
  }, [file, job, preview, jobSlug, refreshRelevantCounts, choices, advanced]);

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

  return (
    <div className="space-y-4">
      {/* No frame around the upload (owner 2026-11-29): the file's preview is the only box, and it
          can widen past the page column. */}
      <div>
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
                <UploadFilePreview
                  preview={preview}
                  columns={uploadColumns(
                    preview.columnNames,
                    jobSourceColumns(job.definition_snapshot)
                  )}
                  refused={refusedColumns(
                    preview.columnNames,
                    jobMode(job.definition_snapshot)
                  )}
                  clearable={clearable}
                  advanced={advanced}
                  onAdvancedChange={setAdvanced}
                  choices={choices}
                  onChoicesChange={setChoices}
                  onCancel={handleCancel}
                />

                {preview.isExcel && (
                  <p className="text-xs text-blue-600">
                    Excel file will be converted to CSV before upload.
                  </p>
                )}

                {/* 2tsdqp: columns an establishment of a legal unit cannot hold refuse the upload. */}
                {refusedColumns(
                  preview.columnNames,
                  jobMode(job.definition_snapshot)
                ).length > 0 && (
                  <div
                    className="bg-red-50 border border-red-200 text-red-700 px-3 py-2 rounded text-sm"
                    data-refused-columns={refusedColumns(
                      preview.columnNames,
                      jobMode(job.definition_snapshot)
                    ).join(",")}
                  >
                    {refusedColumnsMessage(
                      refusedColumns(
                        preview.columnNames,
                        jobMode(job.definition_snapshot)
                      )
                    )}
                  </div>
                )}

                {(() => {
                  // Upload waits until each column the import does not know is approved to be
                  // ignored; the button and the line under it say so, naming the columns.
                  const waiting = unacknowledgedColumns(
                    uploadColumns(
                      preview.columnNames,
                      jobSourceColumns(job.definition_snapshot)
                    ),
                    choices
                  );
                  const refused =
                    refusedColumns(
                      preview.columnNames,
                      jobMode(job.definition_snapshot)
                    ).length > 0;
                  return (
                    <div className="space-y-1">
                      <div className="flex gap-2">
                        <Button
                          onClick={handleConfirmUpload}
                          className="flex-1"
                          disabled={refused || waiting.length > 0}
                        >
                          <Upload className="mr-2 h-4 w-4" />
                          {waiting.length > 0
                            ? `Approve ${waiting.length} ignored ${waiting.length === 1 ? "column" : "columns"} to upload`
                            : `Upload${preview.isExcel ? " (Convert & Upload)" : ""}`}
                        </Button>
                        <Button variant="outline" onClick={handleCancel}>
                          Cancel
                        </Button>
                      </div>
                      {waiting.length > 0 && (
                        <p
                          className="text-sm text-amber-800"
                          data-ignore-approval-needed={waiting.join(",")}
                        >
                          This import does not know {waiting.join(", ")}. Tick
                          &quot;OK to ignore&quot; under{" "}
                          {waiting.length === 1 ? "it" : "each"} in the table,
                          or choose another definition.
                        </p>
                      )}
                    </div>
                  );
                })()}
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
