"use client";

import { useFormStatus } from "react-dom";
import { Button, buttonVariants } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Input } from "@/components/ui/input";
import Link from "next/link";
import React, { useActionState, useRef, useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { ErrorBox } from "@/components/error-box";
import {
  uploadFile,
  type UploadState,
  type UploadView,
} from "@/app/getting-started/upload-file";
import {
  fetchWithAuthRefresh,
  getBrowserRestClient,
} from "@/context/RestClientStore";
import { useRouter } from "next/navigation";
import { fileAsCsvText, isExcelFile } from "./upload-excel";
import { Loader2 } from "lucide-react";

/** Uploads the checked file, saying what it does; disabled, with a spinner, while it works. */
const UploadButton = ({
  label = "Upload",
  working,
}: {
  label?: string;
  working: boolean;
}) => {
  const { pending } = useFormStatus();
  const busy = pending || working;
  return (
    <Button disabled={busy} type="submit" data-upload-submit="">
      {busy && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
      {busy ? "Uploading…" : label}
    </Button>
  );
};

const UploadFormButtons = ({
  error,
  nextPage,
  label,
}: {
  error: string | null;
  nextPage: string;
  label: string;
}) => {
  const { pending } = useFormStatus();
  return (
    <div className="space-y-3">
      {!pending && error ? (
        <ErrorBox>
          <span className="text-sm">Failed to upload file: {error}</span>
        </ErrorBox>
      ) : null}
      <div className="space-x-3">
        <Button disabled={pending} type="submit" data-upload-submit="">
          {label}
        </Button>
        <Link
          href={nextPage}
          className={buttonVariants({ variant: "outline" })}
        >
          Skip
        </Link>
      </div>
    </div>
  );
};

/** A failed upload in the server log, with the person's session (/api/logger). Never throws. */
const reportUploadFailure = (
  message: string,
  context: Record<string, unknown>
) => {
  void fetch("/api/logger", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      level: "error",
      event: { messages: [context, message] },
      location: window.location,
    }),
  }).catch(() => {});
};

/** Stores the form's file through its upload view, from the browser (upload-file.ts). */
const storeFile = async (
  filename: string,
  uploadView: UploadView,
  _previous: UploadState,
  formData: FormData
): Promise<UploadState> => {
  const client = await getBrowserRestClient();
  return uploadFile(formData.get(filename), uploadView, {
    restUrl: client.url,
    fetch: fetchWithAuthRefresh,
    report: reportUploadFailure,
  });
};

/**
 * A step the person confirms with Upload, run before the file is stored: `label` names both, as
 * the Upload button reads (8rjgej: the Regions upload moves the units on a code the file marks
 * missing to no region, public.region_release_units, then stores the file). A failed step stops
 * the upload; its message is shown.
 */
export interface UploadFirst {
  label: string;
  run: () => Promise<void>;
}

/**
 * A check of a chosen file before it is stored: given the file as CSV text, it shows what the
 * upload would do and whether there is anything to upload (5yxn4w, the Regions upload). `canUpload`
 * is false for a file with errors and for one that changes nothing. `first` is a step Upload runs
 * before storing the file.
 */
export type UploadPreview = (csv: string) => Promise<{
  summary: React.ReactNode;
  canUpload: boolean;
  first?: UploadFirst;
}>;

/**
 * The getting-started upload of a CSV or Excel file (owner 2026-11-26: everybody uses Excel). An
 * Excel workbook's first sheet is read in the browser and sent as CSV, so the upload views and the
 * server's checks (upload-csv-check.ts) see one format. With `preview`, Upload first shows what
 * the file would do; nothing is stored until Upload is pressed.
 */
export const UploadCSVForm = ({
  uploadView,
  nextPage,
  refreshRelevantCounts,
  preview,
  canSkip = true,
}: {
  uploadView: UploadView;
  nextPage: string;
  refreshRelevantCounts: () => Promise<void>;
  preview?: UploadPreview;
  /** Whether this step may be passed by without a file. The Regions step offers Skip only once
   *  regions exist (owner 2026-11-26): the rest of the system leans on them. */
  canSkip?: boolean;
}) => {
  const filename = "upload-file";
  const [state, formAction] = useActionState(
    storeFile.bind(null, filename, uploadView),
    { error: null } as UploadState
  );
  const router = useRouter();
  const fileInput = useRef<HTMLInputElement>(null);
  // The checked file, as CSV, while its summary is shown and the person decides.
  const [checked, setChecked] = useState<{
    name: string;
    csv: string;
    summary: React.ReactNode;
    canUpload: boolean;
    first?: UploadFirst;
  } | null>(null);
  const [readError, setReadError] = useState<string | null>(null);
  const [reading, setReading] = useState(false);
  const [firstError, setFirstError] = useState<string | null>(null);
  const [runningFirst, setRunningFirst] = useState(false);

  useGuardedEffect(
    () => {
      if (state.success) {
        router.push(nextPage);
        refreshRelevantCounts();
      }
    },
    [state.success, router, nextPage, refreshRelevantCounts],
    "UploadCSVForm:redirectOnSuccess"
  );

  // The file as the server action takes it: CSV, whatever was chosen.
  const asCsvFile = (name: string, csv: string) =>
    new File([csv], name.replace(/\.(xlsx|xls)$/i, ".csv"), {
      type: "text/csv",
    });

  const submit = async (formData: FormData) => {
    setReadError(null);
    if (checked) {
      if (checked.first) {
        setFirstError(null);
        setRunningFirst(true);
        try {
          await checked.first.run();
        } catch (e) {
          setFirstError(e instanceof Error ? e.message : String(e));
          return;
        } finally {
          setRunningFirst(false);
        }
      }
      const data = new FormData();
      data.set(filename, asCsvFile(checked.name, checked.csv));
      formAction(data);
      return;
    }
    const file = formData.get(filename);
    if (!(file instanceof File) || (file.size === 0 && !file.name)) {
      formAction(formData);
      return;
    }
    if (!isExcelFile(file)) {
      formAction(formData);
      return;
    }
    setReading(true);
    try {
      const data = new FormData();
      data.set(filename, asCsvFile(file.name, await fileAsCsvText(file)));
      formAction(data);
    } catch (e) {
      setReadError(
        `${file.name} could not be read: ${e instanceof Error ? e.message : String(e)}`
      );
    } finally {
      setReading(false);
    }
  };

  // With a check, a chosen file is checked at once (owner 2026-11-26): what it would do shows as
  // soon as it is picked, and Upload is the one step left.
  const check = async (file: File | undefined) => {
    setReadError(null);
    setChecked(null);
    if (!preview || !file) return;
    setReading(true);
    try {
      const csv = await fileAsCsvText(file);
      const { summary, canUpload, first } = await preview(csv);
      setChecked({ name: file.name, csv, summary, canUpload, first });
    } catch (e) {
      setReadError(
        `${file.name} could not be read: ${e instanceof Error ? e.message : String(e)}`
      );
    } finally {
      setReading(false);
    }
  };

  // Cancel drops the picked file and its check, back to the empty form.
  const cancel = () => {
    setChecked(null);
    setReadError(null);
    setFirstError(null);
    if (fileInput.current) fileInput.current.value = "";
  };
  const picked = checked !== null || readError !== null;

  return (
    <form
      action={submit}
      className="bg-ssb-light p-6"
      data-upload-form={uploadView}
    >
      <Label
        className="block mb-4 ml-1 text-sm font-semibold"
        htmlFor={filename}
      >
        Select a CSV or Excel file
      </Label>
      <Input
        ref={fileInput}
        required={!checked}
        id={filename}
        type="file"
        name={filename}
        accept=".csv,.xlsx,.xls"
        className="mb-4 bg-white"
        onChange={(e) => void check(e.target.files?.[0])}
        disabled={reading}
      />
      {reading && preview && (
        <p className="mb-4 text-sm text-gray-600">Checking the file…</p>
      )}
      {readError && (
        <ErrorBox>
          <span className="text-sm">{readError}</span>
        </ErrorBox>
      )}
      {checked && (
        <div
          className="mb-4 rounded border bg-white p-4 text-sm"
          data-upload-preview=""
        >
          <p className="mb-2 font-medium">What {checked.name} would do</p>
          {checked.summary}
        </div>
      )}
      {preview ? (
        // The picker stays open (owner 2026-11-26): another file is checked at once in its place.
        // With a picked file the choice is Upload or Cancel, Upload only when there is something to
        // upload; before a file is picked, Skip goes on without one.
        <div className="space-y-3">
          {state.error && (
            <ErrorBox>
              <span className="text-sm">
                Failed to upload file: {state.error}
              </span>
            </ErrorBox>
          )}
          {firstError && (
            <ErrorBox>
              <span className="text-sm">
                {checked?.first?.label} failed, so nothing was uploaded:{" "}
                {firstError}
              </span>
            </ErrorBox>
          )}
          <div className="space-x-3">
            {checked?.canUpload && (
              <UploadButton
                label={checked.first?.label}
                working={runningFirst}
              />
            )}
            {picked ? (
              <Button
                type="button"
                variant="outline"
                onClick={cancel}
                disabled={reading}
              >
                Cancel
              </Button>
            ) : canSkip ? (
              <Link
                href={nextPage}
                className={buttonVariants({ variant: "outline" })}
              >
                Skip
              </Link>
            ) : null}
          </div>
        </div>
      ) : (
        <UploadFormButtons
          error={state.error}
          nextPage={nextPage}
          label={reading ? "Reading the file…" : "Upload"}
        />
      )}
    </form>
  );
};
