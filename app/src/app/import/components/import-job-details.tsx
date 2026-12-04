"use client";

import React from "react";
import Link from "next/link";
import { useTimeFrame } from "@/atoms/app-derived";
import { useDetailsPageData } from "@/atoms/edits";
import { InfoPopover } from "@/components/info-popover";
import { summarizeJob, type JobValiditySource } from "@/lib/import-job-summary";
import { cn } from "@/lib/utils";
import { dateFormatLabel } from "@/lib/import-date-format";
import type { Enums } from "@/lib/database.types";

interface ImportJobDetailsProps {
  /** The job's dating, source and comment fields, its description and data table. */
  job: JobValiditySource & {
    description: string | null;
    data_table_name?: string | null;
    /** The job it was made from (import_job.derived_from_job_id), its slug embedded when selected. */
    derived_from_job_id?: number | null;
    derived_from_job?: { slug: string } | null;
  };
  /** The definition the job was made from; only its name is shown. */
  definition: { name: string | null } | null;
  className?: string;
  /** Show the job's data table: on the data page, which lists its rows. */
  showTable?: boolean;
  /** The form of the job's dates (import_job.date_format), shown on the data page. */
  dateFormat?: Enums<"import_date_format"> | null;
  /** The job's steps in a few words, with the ones that did not run and why behind an (i). */
  steps?: { summary: string; notRun: string };
}

/**
 * One line under a job page's heading: Definition · Description · Time frame
 * · Data source · Table · Derived from · Comment, each a muted label and its value
 * (lib/import-job-summary.ts). The data source shows its code with an (i)
 * for the name, as in the job list; a comment is cut short with an (i) to
 * read it all. On a narrow screen the line wraps between items, never inside
 * one. Used by the upload pages and the job's data page.
 */
export function ImportJobDetails({ job, definition, className, showTable = false, dateFormat, steps }: ImportJobDetailsProps) {
  const { timeFrames } = useTimeFrame();
  const { dataSources } = useDetailsPageData();
  const summary = summarizeJob(job, timeFrames, dataSources);

  const items: { label: string; value: React.ReactNode }[] = [
    { label: "Definition", value: definition?.name ?? "—" },
    // A job's description starts as its definition's name; shown only when the user changed it.
    ...(job.description && job.description !== definition?.name ? [{ label: "Description", value: job.description }] : []),
    { label: "Time frame", value: <>{summary.timeFrame}{summary.period && <span className="text-zinc-500"> ({summary.period})</span>}</> },
    {
      label: "Data source",
      value: (
        <span className="inline-flex items-center gap-1">
          {job.default_data_source_code ? (
            <span className="font-mono">{job.default_data_source_code}</span>
          ) : (
            <span>From file</span>
          )}
          <InfoPopover label="About the data source" title="Data source" side="bottom">
            {summary.dataSource ?? "The job names no source: each row's own source is used, or the import definition's."}
          </InfoPopover>
        </span>
      ),
    },
    ...(dateFormat ? [{ label: "Dates", value: dateFormatLabel(dateFormat) }] : []),
    ...(steps?.summary
      ? [{
          label: "Steps",
          value: (
            <span className="inline-flex items-center gap-1">
              <span>{steps.summary}</span>
              {steps.notRun && (
                <InfoPopover label="Which steps did not run" title="Steps not run" side="bottom">
                  {steps.notRun}
                </InfoPopover>
              )}
            </span>
          ),
        }]
      : []),
    ...(showTable && job.data_table_name ? [{ label: "Table", value: <span className="font-mono">{job.data_table_name}</span> }] : []),
    ...(job.derived_from_job_id
      ? [{
          label: "Derived from",
          value: job.derived_from_job ? (
            <Link href={`/import/jobs/${job.derived_from_job.slug}/data`} className="underline">
              job {job.derived_from_job.slug}
            </Link>
          ) : (
            <>job {job.derived_from_job_id}</>
          ),
        }]
      : []),
    ...(summary.comment
      ? [{
          label: "Comment",
          value: (
            <span className="inline-flex max-w-[20rem] items-center gap-1">
              <span className="truncate">{summary.comment}</span>
              <InfoPopover label="Read the whole comment" title="Comment" side="bottom">
                <span className="whitespace-pre-wrap">{summary.comment}</span>
              </InfoPopover>
            </span>
          ),
        }]
      : []),
  ];

  return (
    <p className={cn("flex flex-wrap items-center gap-x-1.5 gap-y-0.5 text-sm", className)} data-import-job-summary>
      {items.map((item, i) => (
        <span key={item.label} className="inline-flex items-center gap-1 whitespace-nowrap" data-summary-field={item.label}>
          <span className="text-zinc-500">{item.label}</span>
          <span className="text-zinc-900">{item.value}</span>
          {/* The separator ends its item, so a wrapped line begins with a label. */}
          {i < items.length - 1 && <span className="text-zinc-300" aria-hidden>·</span>}
        </span>
      ))}
    </p>
  );
}
