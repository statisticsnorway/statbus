"use client";

export const dynamic = "force-dynamic";

import React, { useMemo, useRef, useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { useSWRConfig } from "swr";
import {
  useSWRWithAuthRefresh,
  isJwtExpiredError,
  JwtExpiredError,
} from "@/hooks/use-swr-with-auth-refresh";
import { getBrowserRestClient } from "@/context/RestClientStore";
import { Spinner } from "@/components/ui/spinner";
import { cn, formatDuration } from "@/lib/utils";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Badge } from "@/components/ui/badge";
import { Progress } from "@/components/ui/progress";
import { StackedProgress } from "@/components/ui/stacked-progress";
import { formatDistanceToNow } from "date-fns";
import {
  AlertCircle,
  CheckCircle,
  Clock,
  FileUp,
  FolderSearch,
  Hourglass,
  Loader,
  MoreHorizontal,
  ThumbsDown,
  ThumbsUp,
  Trash2,
  ChevronRight,
  CircleStop,
} from "lucide-react";
import { JobErrorDisplay } from "@/components/import/ErrorDisplay";
import {
  APPROVED_ROWS,
  approveJob,
  approveLabel,
  useReviewRowCounts,
  type ApprovedRows,
} from "@/components/import/ApproveRows";
import { Enums, Tables } from "@/lib/database.types";
import { useDataTable } from "@/hooks/use-data-table";
import { DataTable } from "@/components/data-table/data-table";
import { DataTableToolbar } from "@/components/data-table/data-table-toolbar";
import { DataTableColumnHeader } from "@/components/data-table/data-table-column-header";
import { ColumnDef } from "@tanstack/react-table";
import {
  useQueryState,
  parseAsString,
  parseAsArrayOf,
  parseAsInteger,
} from "nuqs";
import Link from "next/link";
import { processedBar, processedText, rowCounts } from "./failed-job";
import { Checkbox } from "@/components/ui/checkbox";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  DataTableActionBar,
  DataTableActionBarAction,
  DataTableActionBarSelection,
} from "@/components/data-table/data-table-action-bar";
import { Button } from "@/components/ui/button";
import { type ImportJobWithDetails as ImportJob } from "@/atoms/import";
import { useBaseData } from "@/atoms/base-data";
import { useTimeFrame } from "@/atoms/app-derived";
import { useDetailsPageData } from "@/atoms/edits";
import { summarizeJob } from "@/lib/import-job-summary";
import { InfoPopover } from "@/components/info-popover";
import { statbusConfig } from "@/lib/statbus-config";
import {
  canCancelImportJob,
  cancelImportJobQuestion,
  cancelledJobText,
} from "./cancel-job";

const SWR_KEY_IMPORT_JOBS = "/api/import-jobs";

const formatDate = (dateString: string | null): string => {
  if (dateString === null) return "N/A";
  if (dateString === "infinity") return "Present";
  try {
    const date = new Date(dateString);
    if (isNaN(date.getTime())) return "Invalid Date";
    return date.toLocaleDateString("nb-NO", {
      day: "numeric",
      month: "short",
      year: "numeric",
    });
  } catch (e) {
    return dateString;
  }
};

const formatNumber = (num: number | null | undefined): string => {
  if (num === null || num === undefined) return "0";
  return num.toLocaleString("nb-NO");
};

const jobStatuses = [
  { value: "waiting_for_upload", label: "Waiting for Upload", icon: FileUp },
  { value: "upload_completed", label: "Uploaded", icon: Loader },
  { value: "preparing_data", label: "Preparing", icon: Loader },
  { value: "analysing_data", label: "Analyzing", icon: Hourglass },
  { value: "processing_data", label: "Processing", icon: Hourglass },
  { value: "waiting_for_review", label: "Review", icon: AlertCircle },
  { value: "approved", label: "Approved", icon: ThumbsUp },
  { value: "finished", label: "Finished", icon: CheckCircle },
  { value: "rejected", label: "Rejected", icon: ThumbsDown },
  { value: "stopped", label: "Cancelled", icon: CircleStop },
  // A job that imported nothing, such as one whose file has a date not in the job's form (vtz970).
  { value: "failed", label: "Failed", icon: AlertCircle },
] as const;

type JobStatusValue = (typeof jobStatuses)[number]["value"];
const jobStatusValues = jobStatuses.map((s) => s.value);

// Custom nuqs parser for job statuses
const parseAsJobStatus = {
  parse: (value: string): JobStatusValue | null => {
    return (jobStatusValues as readonly string[]).includes(value)
      ? (value as JobStatusValue)
      : null;
  },
  serialize: (value: JobStatusValue): string => value,
};

const getUploadPathForJob = (job: ImportJob): string => {
  const mode = job.import_definition?.mode;
  if (!mode) return `/import/upload/${job.slug}`;

  switch (mode) {
    case "legal_unit":
      return `/import/legal-units/upload/${job.slug}`;
    case "establishment_formal":
      return `/import/establishments/upload/${job.slug}`;
    case "establishment_informal":
      return `/import/establishments-without-legal-unit/upload/${job.slug}`;
    default:
      // Every other mode (identifier correction, generic and custom jobs) uses the shared upload page.
      return `/import/upload/${job.slug}`;
  }
};

const fetcher = async (
  key: string
): Promise<{ data: ImportJob[]; count: number | null }> => {
  const client = await getBrowserRestClient();
  if (!client) throw new Error("REST client not available");

  const [path, queryString] = key.split("?");

  if (path !== SWR_KEY_IMPORT_JOBS) {
    throw new Error(`Unrecognized SWR key pattern: ${key}`);
  }

  const searchParams = new URLSearchParams(queryString);
  const page = parseInt(searchParams.get("page") || "1", 10) - 1;
  const pageSize = parseInt(searchParams.get("perPage") || "10", 10);
  const sortParam = searchParams.get("sort");
  const description = searchParams.get("description");
  // nuqs stringifies arrays, so get all 'state' params
  const stateParams = searchParams.getAll("state").flatMap((s) => s.split(","));
  const states = stateParams.filter((s): s is JobStatusValue =>
    (jobStatusValues as readonly string[]).includes(s)
  );

  const from = page * pageSize;
  const to = from + pageSize - 1;

  let queryBuilder = client
    .from("import_job")
    .select("*, import_definition(slug, name, mode, custom), corrections_applied_job(id, slug), derived_from_job:derived_from_job_id(slug)", {
      count: "exact",
    })
    .range(from, to);

  if (sortParam) {
    const [id, dir] = sortParam.split(".");
    if (id && dir) {
      queryBuilder = queryBuilder.order(id, { ascending: dir === "asc" });
    }
  } else {
    queryBuilder = queryBuilder.order("created_at", { ascending: false });
  }

  if (description) {
    queryBuilder = queryBuilder.ilike("description", `%${description}%`);
  }
  if (states.length > 0) {
    queryBuilder = queryBuilder.in("state", states);
  }

  const { data, error, count } = await queryBuilder;
  if (error) {
    console.error("SWR Fetcher error (list jobs):", error);
    if (isJwtExpiredError(error)) throw new JwtExpiredError();
    throw error;
  }
  return { data: data as ImportJob[], count };
};

export default function ImportJobsPage() {
  const { mutate } = useSWRConfig();
  const [errorToShow, setErrorToShow] = useState<string | null>(null);
  const eventSourceRef = useRef<EventSource | null>(null);
  const [isDeleting, setIsDeleting] = useState(false);
  const { statbusUsers } = useBaseData();
  const { timeFrames } = useTimeFrame();
  const { dataSources } = useDetailsPageData();

  // Read state directly from URL to build the SWR key
  const [page] = useQueryState("page", parseAsInteger.withDefault(1));
  const [perPage] = useQueryState("perPage", parseAsInteger.withDefault(10));
  const [sort] = useQueryState("sort", parseAsString.withDefault(""));
  const [description] = useQueryState(
    "description",
    parseAsString.withDefault("")
  );
  const [states] = useQueryState(
    "state",
    parseAsArrayOf(parseAsJobStatus).withDefault([])
  );

  const swrKey = useMemo(() => {
    const params = new URLSearchParams();
    params.set("page", String(page));
    params.set("perPage", String(perPage));
    if (sort) params.set("sort", sort);
    if (description) params.set("description", description);
    // parseAsArrayOf uses a comma-separated string, so we pass that along.
    if (states.length > 0) params.set("state", states.join(","));

    return `${SWR_KEY_IMPORT_JOBS}?${params.toString()}`;
  }, [page, perPage, sort, description, states]);

  const {
    data,
    error: swrError,
    isLoading,
  } = useSWRWithAuthRefresh<{ data: ImportJob[]; count: number | null }, Error>(
    swrKey,
    fetcher,
    { revalidateOnFocus: false, keepPreviousData: true },
    "ImportJobsPage:jobs"
  );

  const jobsData = useMemo(() => data?.data ?? [], [data?.data]);
  const totalJobs = data?.count ?? 0;

  // Memoize the job IDs string to prevent re-renders from creating a new SSE connection.
  const jobIdsForSSE = useMemo(
    () => jobsData.map((job) => job.id).join(","),
    [jobsData]
  );

  useGuardedEffect(
    () => {
      // We wait for the initial load to complete before establishing the SSE connection.
      // This ensures we have the list of jobs to get UPDATES for.
      // If jobsData is empty after loading, we still connect to get INSERTs.
      if (isLoading) return;

      // Use the memoized string for the SSE URL
      const sseUrl = `/api/sse/import-jobs?ids=${jobIdsForSSE}&scope=updates_and_all_inserts`;
      const source = new EventSource(sseUrl);
      eventSourceRef.current = source;

      source.addEventListener("heartbeat", (event) => {
        if (statbusConfig.debug) {
          const heartbeat = JSON.parse(event.data);
          console.log("SSE Heartbeat on jobs page:", heartbeat);
        }
      });

      source.onmessage = (event) => {
        try {
          if (!event.data) return;
          const ssePayload = JSON.parse(event.data);
          if (ssePayload.type === "connection_established") return;

          if (!ssePayload.verb || !ssePayload.import_job) {
            console.error("Invalid SSE payload", ssePayload);
            return;
          }

          // Optimistically update SWR cache without revalidation
          mutate(
            swrKey,
            (
              currentData:
                | { data: ImportJob[]; count: number | null }
                | undefined
            ) => {
              if (!currentData) return currentData;

              let newJobs = [...currentData.data];
              let newCount = currentData.count;

              if (ssePayload.verb === "UPDATE") {
                const updatedJob = ssePayload.import_job;
                const index = newJobs.findIndex(
                  (job) => job.id === updatedJob.id
                );
                if (index !== -1) {
                  newJobs[index] = updatedJob;
                }
              } else if (ssePayload.verb === "INSERT") {
                const newJob = ssePayload.import_job;
                if (!newJobs.some((job) => job.id === newJob.id)) {
                  newJobs.unshift(newJob); // Add to the top for visibility
                  if (newCount !== null) newCount++;
                }
              } else if (ssePayload.verb === "DELETE") {
                const jobToDelete = ssePayload.import_job;
                const preDeleteLength = newJobs.length;
                newJobs = newJobs.filter((job) => job.id !== jobToDelete.id);
                if (newCount !== null && newJobs.length < preDeleteLength) {
                  newCount--;
                }
              }

              return { data: newJobs, count: newCount };
            },
            { revalidate: false }
          );
        } catch (error) {
          console.error("Error processing SSE message:", error);
        }
      };

      source.onerror = (error) => {
        console.error("SSE connection error:", error);
        source.close();
      };

      return () => {
        eventSourceRef.current?.close();
      };
    },
    [isLoading, mutate, swrKey, jobIdsForSSE],
    "ImportJobsPage:sseListener"
  );

  // Ref to hold the current SWR key, allows handleDeleteJobs to be stable
  const swrKeyRef = useRef(swrKey);
  useGuardedEffect(
    () => {
      swrKeyRef.current = swrKey;
    },
    [swrKey],
    "ImportJobsPage:updateSwrKeyRef"
  );

  const handleDeleteJobs = React.useCallback(
    async (jobIds: number[]) => {
      if (
        !window.confirm(
          `Are you sure you want to delete ${jobIds.length} job(s)? This action cannot be undone.`
        )
      ) {
        return;
      }
      setIsDeleting(true);
      try {
        const client = await getBrowserRestClient();
        const { error } = await client
          .from("import_job")
          .delete()
          .in("id", jobIds);
        if (error) throw error;
        mutate(swrKeyRef.current);
      } catch (err: unknown) {
        console.error("Failed to delete import jobs:", err);
        alert(
          `Error deleting jobs: ${err instanceof Error ? err.message : String(err)}`
        );
      } finally {
        setIsDeleting(false);
      }
    },
    [mutate]
  );

  const handleCancelJob = React.useCallback(
    async (jobId: number, state: Enums<"import_job_state">) => {
      if (!window.confirm(cancelImportJobQuestion(state))) return;
      const client = await getBrowserRestClient();
      const { error } = await client.rpc("import_job_stop", { job_id: jobId });
      if (error) {
        console.error("Failed to cancel import job:", error);
        alert(`Error cancelling the job: ${error.message}`);
      }
      mutate(swrKeyRef.current);
    },
    [mutate]
  );

  const columns = useMemo<ColumnDef<ImportJob>[]>(
    () => [
      {
        id: "select",
        // The 16 px box after the cell's 8 px left padding; the next column's
        // own left padding gives the same 8 px after it.
        size: 24,
        header: ({ table }) => (
          <Checkbox
            checked={
              table.getIsAllPageRowsSelected() ||
              (table.getIsSomePageRowsSelected() && "indeterminate")
            }
            onCheckedChange={(value) =>
              table.toggleAllPageRowsSelected(!!value)
            }
            aria-label="Select all"
          />
        ),
        cell: ({ row }) => (
          <Checkbox
            checked={row.getIsSelected()}
            onCheckedChange={(value) => row.toggleSelected(!!value)}
            aria-label="Select row"
          />
        ),
        enableSorting: false,
        enableHiding: false,
      },
      {
        id: "id",
        accessorKey: "id",
        // Fits the title, its sort arrow and a five-digit id, so the space
        // left and right of the centred values is the same.
        size: 54,
        header: ({ column }) => (
          <DataTableColumnHeader column={column} title="ID" align="center" />
        ),
        cell: ({ row }) => {
          const job = row.original;
          if (job.state === "waiting_for_upload") {
            return (
              <Link
                href={getUploadPathForJob(job)}
                className="block text-center text-xs hover:underline"
              >
                {job.id}
              </Link>
            );
          }
          return <div className="text-center text-xs">{job.id}</div>;
        },
        enableSorting: true,
      },
      {
        id: "description",
        accessorKey: "description",
        header: ({ column }) => (
          <DataTableColumnHeader column={column} title="Description" />
        ),
        cell: ({ row }) => {
          const job = row.original;
          // The job's comment, from the import page (lib/import-job-summary.ts), under its description.
          const comment = summarizeJob(job, timeFrames, dataSources).comment;
          const title =
            job.state === "waiting_for_upload" ? (
              <Link
                href={getUploadPathForJob(job)}
                className="font-medium hover:underline"
              >
                {job.description}
              </Link>
            ) : (
              <div className="font-medium">{job.description}</div>
            );
          // A correction job whose corrections are applied is done with: toned down, naming the job
          // made from it (public.corrections_applied_job). A job made from another names it.
          const applied = job.corrections_applied_job;
          return (
            <div className={cn("min-w-0", applied && "text-zinc-400")} data-job-corrections-applied={applied?.id}>
              {title}
              {applied && (
                <div className="text-xs">
                  Applied:{" "}
                  <Link href={`/import/jobs/${applied.slug}/data`} className="hover:underline">
                    job {applied.id}
                  </Link>
                </div>
              )}
              {job.derived_from_job_id && !applied && (
                <div className="text-xs text-zinc-500" data-job-derived-from={job.derived_from_job_id}>
                  Derived from{" "}
                  {job.derived_from_job ? (
                    <Link href={`/import/jobs/${job.derived_from_job.slug}/data`} className="hover:underline">
                      job {job.derived_from_job_id}
                    </Link>
                  ) : (
                    <>job {job.derived_from_job_id}</>
                  )}
                </div>
              )}
              {comment && (
                <div
                  className="max-w-xs truncate text-xs text-zinc-500"
                  title={comment}
                  data-job-comment
                >
                  {comment}
                </div>
              )}
            </div>
          );
        },
        meta: {
          label: "Description",
          placeholder: "Filter descriptions...",
          variant: "text",
        },
        enableColumnFilter: true,
      },
      {
        id: "time_frame",
        header: "Time frame",
        enableSorting: false,
        cell: ({ row }) => {
          const s = summarizeJob(row.original, timeFrames, dataSources);
          return (
            <div
              className="text-xs"
              data-job-time-frame={row.original.time_frame_ident ?? undefined}
            >
              <div className="font-medium whitespace-nowrap">{s.timeFrame}</div>
              {s.period && (
                <div className="text-zinc-500 whitespace-nowrap">
                  {s.period}
                </div>
              )}
            </div>
          );
        },
      },
      {
        id: "data_source",
        header: "Source",
        enableSorting: false,
        cell: ({ row }) => {
          const job = row.original;
          const s = summarizeJob(job, timeFrames, dataSources);
          return (
            <span
              className="inline-flex items-center gap-1 text-xs whitespace-nowrap"
              data-job-source={job.default_data_source_code ?? undefined}
            >
              {job.default_data_source_code ? (
                <span className="font-mono">
                  {job.default_data_source_code}
                </span>
              ) : (
                <span className="text-zinc-400">From file</span>
              )}
              <InfoPopover
                label={`About the data source of job ${job.id}`}
                title="Data source"
              >
                {s.dataSource ??
                  "The job names no source: each row's own source is used, or the import definition's."}
              </InfoPopover>
            </span>
          );
        },
      },
      {
        id: "state",
        accessorKey: "state",
        minSize: 140,
        header: ({ column }) => (
          <DataTableColumnHeader column={column} title="Status" />
        ),
        cell: ({ row }) => {
          const job = row.original;
          const status = jobStatuses.find((s) => s.value === job.state);
          const statusBadge = (
            <Badge
              variant="secondary"
              className={
                job.state === "waiting_for_review"
                  ? "bg-amber-100 text-amber-800 hover:bg-amber-200"
                  : ""
              }
            >
              {status?.icon && <status.icon className="mr-2 h-4 w-4" />}
              {status?.label ?? job.state}
            </Badge>
          );

          const badgeAndError = (
            <div className="flex items-center space-x-2">
              {statusBadge}
              {job.error && (
                <Dialog>
                  <DialogTrigger asChild>
                    <button
                      onClick={(e) => {
                        // The badge sits in the row's link to the data page: the icon opens the
                        // error instead of following it.
                        e.preventDefault();
                        e.stopPropagation();
                        setErrorToShow(job.error);
                      }}
                      className="text-red-500 hover:text-red-700"
                      title="Show error details"
                    >
                      <AlertCircle className="h-4 w-4" />
                    </button>
                  </DialogTrigger>
                </Dialog>
              )}
            </div>
          );

          const { total_rows } = job;

          const analysisShowsRows =
            job.state === "processing_data" ||
            job.state === "finished" ||
            job.state === "waiting_for_review" ||
            job.state === "rejected";
          const rowCountDisplay =
            !analysisShowsRows &&
            total_rows !== null &&
            total_rows !== undefined ? (
              <div className="text-xs text-gray-500 font-mono">
                {formatNumber(total_rows)} Rows
              </div>
            ) : null;

          let processingDetails = null;
          if (job.state === "processing_data") {
            processingDetails = (
              <div className="text-xs text-gray-500">
                Processing data in batches...
              </div>
            );
          } else if (job.state === "stopped") {
            const cancelledBy = statbusUsers.find(
              (user: Tables<"user">) => user.id === job.stopped_by_user_id
            )?.display_name;
            processingDetails = (
              <div className="text-xs text-gray-500" data-job-cancelled="">
                {cancelledJobText(cancelledBy, job.imported_rows)}
              </div>
            );
          }

          const hasDetails = rowCountDisplay || processingDetails;

          return (
            <div>
              {/* A job waiting for its file links to the upload; every other job, cancelled
                  included, links to its data page (gvbvh2). */}
              {job.state === "waiting_for_upload" ? (
                <Link href={getUploadPathForJob(job)}>{badgeAndError}</Link>
              ) : (
                <Link href={`/import/jobs/${job.slug}/data`}>
                  {badgeAndError}
                </Link>
              )}
              {hasDetails && (
                <div className="mt-1 space-y-0.5">
                  {rowCountDisplay}
                  {processingDetails}
                </div>
              )}
            </div>
          );
        },
        meta: {
          label: "Status",
          variant: "multiSelect",
          options: [...jobStatuses],
        },
        enableColumnFilter: true,
      },
      {
        id: "analysed",
        header: "Analysis",
        minSize: 160,
        cell: ({ row }) => {
          const {
            total_rows,
            analysis_completed_pct,
            state,
            current_step_code,
            definition_snapshot,
            slug,
          } = row.original;
          if (total_rows === null || total_rows === undefined) {
            return <span className="text-xs text-gray-400">-</span>;
          }

          const showProgress =
            (state === "analysing_data" ||
              state === "processing_data" ||
              state === "finished" ||
              state === "waiting_for_review" ||
              state === "rejected" ||
              state === "stopped" ||
              // A job a date failed ends after analysis: its counts show every problem (tvmtk4).
              state === "failed") &&
            analysis_completed_pct !== null &&
            analysis_completed_pct !== undefined;

          let stepDetails = null;
          if (
            state === "analysing_data" &&
            current_step_code &&
            definition_snapshot?.import_step_list
          ) {
            const analysisSteps = definition_snapshot.import_step_list.filter(
              (s) => s.analyse_procedure
            );
            const currentStepIndex = analysisSteps.findIndex(
              (s) => s.code === current_step_code
            );
            const totalAnalysisSteps = analysisSteps.length;

            if (currentStepIndex !== -1 && totalAnalysisSteps > 0) {
              stepDetails = (
                <div className="text-xs text-gray-500">
                  Step {currentStepIndex + 1} of {totalAnalysisSteps} (
                  {current_step_code})
                </div>
              );
            }
          }

          if (!stepDetails && !showProgress) {
            return <span className="text-xs text-gray-400">-</span>;
          }

          const isAnalysisComplete = analysis_completed_pct === 100;

          return (
            <div className="space-y-1">
              {isAnalysisComplete &&
                (() => {
                  const { ok, warn, err } = rowCounts(row.original);
                  const content = (
                    <div className="space-y-0.5">
                      <StackedProgress
                        segments={[
                          {
                            value: total_rows > 0 ? (ok / total_rows) * 100 : 0,
                            className: "bg-green-800",
                          },
                          {
                            value:
                              total_rows > 0 ? (warn / total_rows) * 100 : 0,
                            className: "bg-yellow-600",
                          },
                          {
                            value:
                              total_rows > 0 ? (err / total_rows) * 100 : 0,
                            className: "bg-red-700",
                          },
                        ]}
                        className="h-1.5"
                      />
                      <div className="text-xs font-mono whitespace-nowrap" data-analysis-counts="">
                        <span className="text-green-900">
                          {formatNumber(ok)} ok
                        </span>
                        {warn > 0 && (
                          <span className="text-yellow-600">
                            {" "}
                            {formatNumber(warn)} warn
                          </span>
                        )}
                        {err > 0 && (
                          <span className="text-red-600">
                            {" "}
                            {formatNumber(err)} err
                          </span>
                        )}
                      </div>
                    </div>
                  );
                  return (
                    <Link
                      href={`/import/jobs/${slug}/data`}
                      className="underline"
                    >
                      {content}
                    </Link>
                  );
                })()}
              {stepDetails}
              {showProgress && !isAnalysisComplete && (
                <div className="flex items-center space-x-2">
                  <Progress
                    value={analysis_completed_pct ?? 0}
                    className="h-1.5 flex-grow"
                  />
                  <span className="text-xs text-gray-500 font-mono">
                    {Math.round(analysis_completed_pct ?? 0)}%
                  </span>
                </div>
              )}
            </div>
          );
        },
      },
      {
        id: "analysis_speed",
        header: "Analysis (r/s)",
        minSize: 90,
        accessorKey: "analysis_rows_per_sec",
        cell: ({ row }) => {
          const {
            analysis_rows_per_sec: speed,
            analysis_start_at,
            analysis_stop_at,
            analysis_completed_pct,
            state,
          } = row.original;

          const speedDisplay = speed ? (
            <div className="text-xs font-mono">{Number(speed).toFixed(2)}</div>
          ) : (
            <span className="text-xs text-gray-400">-</span>
          );

          if (analysis_start_at && analysis_stop_at) {
            const startTime = new Date(analysis_start_at).getTime();
            const endTime = new Date(analysis_stop_at).getTime();
            const durationSeconds = (endTime - startTime) / 1000;
            if (durationSeconds > 0) {
              const totalTime = formatDuration(durationSeconds);
              return (
                <div>
                  {speedDisplay}
                  {totalTime && (
                    <div
                      className="text-xs text-gray-500 font-mono"
                      title="Total analysis time"
                    >
                      {totalTime}
                    </div>
                  )}
                </div>
              );
            }
          }

          // ETR for analysis is based on wall-clock time and percentage complete, as 'analysis_rows_per_sec' is not a live metric.
          if (
            state === "analysing_data" &&
            analysis_start_at &&
            analysis_completed_pct &&
            analysis_completed_pct > 0 &&
            analysis_completed_pct < 100
          ) {
            const startTime = new Date(analysis_start_at).getTime();
            const now = Date.now();
            const elapsedMilliseconds = now - startTime;

            if (elapsedMilliseconds > 1000) {
              // Only calculate if more than a second has passed
              const totalEstimatedMilliseconds =
                (elapsedMilliseconds / analysis_completed_pct) * 100;
              const remainingMilliseconds =
                totalEstimatedMilliseconds - elapsedMilliseconds;
              const remainingSeconds = remainingMilliseconds / 1000;
              const timeLeft = formatDuration(remainingSeconds);

              return (
                <div>
                  {speedDisplay}
                  {timeLeft && (
                    <div
                      className="text-xs text-gray-500 font-mono"
                      title="Estimated time remaining"
                    >
                      ~ {timeLeft}
                    </div>
                  )}
                </div>
              );
            }
          }

          return speedDisplay;
        },
      },
      {
        id: "processed",
        header: "Processed",
        minSize: 120,
        cell: ({ row }) => {
          const {
            imported_rows,
            total_rows,
            slug,
            import_completed_pct,
            state,
            error_count,
          } = row.original;
          if (total_rows === null || total_rows === undefined) {
            return <span className="text-xs text-gray-400">-</span>;
          }

          if (state === "rejected") {
            return <span className="text-xs text-gray-400">⛔ Rejected</span>;
          }

          if (state === "waiting_for_review") {
            return <span className="text-xs text-gray-400">-</span>;
          }

          const bar = processedBar({ state, total_rows, imported_rows, error_count, import_completed_pct });

          return (
            <Link href={`/import/jobs/${slug}/data`} className="block">
              {bar && (
                <div className="flex items-center space-x-2" data-processed-bar={bar.failed ? "failed" : "regular"}>
                  <Progress
                    value={bar.value}
                    className={cn("h-1.5 flex-grow", bar.failed && "bg-red-200 [&>[data-slot=progress-indicator]]:bg-red-600")}
                  />
                  <span className={cn("text-xs font-mono", bar.failed ? "text-red-600" : "text-gray-500")}>
                    {bar.value
                      .toFixed(2)
                      .replace(/\.?0+$/, "")}
                    %
                  </span>
                </div>
              )}
              <div className={cn("text-xs font-mono whitespace-nowrap underline", state === "failed" && "text-red-600")} data-processed-count="">
                {processedText({ state, total_rows, imported_rows, error_count, import_completed_pct })}
              </div>
            </Link>
          );
        },
      },
      {
        id: "processing_speed",
        header: "Processing (r/s)",
        minSize: 90,
        accessorKey: "import_rows_per_sec",
        cell: ({ row }) => {
          const {
            import_rows_per_sec: speed,
            total_rows,
            imported_rows,
            state,
            processing_start_at,
            processing_stop_at,
          } = row.original;

          const speedDisplay = speed ? (
            <div className="text-xs font-mono">{Number(speed).toFixed(2)}</div>
          ) : (
            <span className="text-xs text-gray-400">-</span>
          );

          if (processing_start_at && processing_stop_at) {
            const startTime = new Date(processing_start_at).getTime();
            const endTime = new Date(processing_stop_at).getTime();
            const durationSeconds = (endTime - startTime) / 1000;
            if (durationSeconds > 0) {
              const totalTime = formatDuration(durationSeconds);
              return (
                <div>
                  {speedDisplay}
                  {totalTime && (
                    <div
                      className="text-xs text-gray-500 font-mono"
                      title="Total processing time"
                    >
                      {totalTime}
                    </div>
                  )}
                </div>
              );
            }
          }

          if (
            state !== "processing_data" ||
            !speed ||
            speed <= 0 ||
            !total_rows
          ) {
            return speedDisplay;
          }

          const rowsLeft = total_rows - (imported_rows ?? 0);
          if (rowsLeft <= 0) return speedDisplay;

          const secondsLeft = rowsLeft / speed;
          const timeLeft = formatDuration(secondsLeft);

          return (
            <div>
              {speedDisplay}
              {timeLeft && (
                <div
                  className="text-xs text-gray-500 font-mono"
                  title="Estimated time remaining"
                >
                  ~ {timeLeft}
                </div>
              )}
            </div>
          );
        },
      },
      {
        id: "created_at",
        minSize: 100,
        header: ({ column }) => (
          <DataTableColumnHeader column={column} title="Created" />
        ),
        accessorKey: "created_at",
        cell: ({ row }) => {
          const created_at = row.original.created_at;
          const created_by = statbusUsers.find(
            (user: Tables<"user">) => user.id === row.original.user_id
          )?.display_name;

          return created_at ? (
            <div className="flex flex-col space-y-0.5 leading-tight whitespace-nowrap text-gray-500">
              <small>
                {formatDistanceToNow(new Date(created_at), { addSuffix: true })}
              </small>
              <small>By {created_by}</small>
            </div>
          ) : (
            <span className="text-xs text-gray-400">-</span>
          );
        },
        enableSorting: true,
      },
      {
        id: "expires_at",
        header: ({ column }) => (
          <DataTableColumnHeader column={column} title="Expires" />
        ),
        accessorKey: "expires_at",
        cell: ({ row }) => {
          const expires = row.original.expires_at;
          return expires ? (
            <div className="text-xs text-gray-500">
              {formatDistanceToNow(new Date(expires), { addSuffix: true })}
            </div>
          ) : (
            <span className="text-xs text-gray-400">-</span>
          );
        },
        enableSorting: true,
      },
      {
        id: "actions",
        size: 48,
        cell: ({ row, table }) => {
          const job = row.original;
          const handleApproveReject = async (
            choice: { approve: ApprovedRows } | "rejected"
          ) => {
            try {
              if (choice === "rejected") {
                const client = await getBrowserRestClient();
                const { error } = await client
                  .from("import_job")
                  .update({ state: "rejected" })
                  .eq("id", job.id);
                if (error) throw error;
              } else {
                await approveJob(job.id, choice.approve);
              }
              mutate(swrKeyRef.current);
            } catch (err: unknown) {
              console.error("Failed to review job:", err);
              alert(
                `Error: ${err instanceof Error ? err.message : String(err)}`
              );
            }
          };
          return (
            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button variant="ghost" className="h-8 w-8 p-0">
                  <span className="sr-only">Open menu</span>
                  <MoreHorizontal className="h-4 w-4" />
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="end">
                <DropdownMenuItem asChild>
                  <Link href={`/import/jobs/${job.slug}/data`}>
                    <FolderSearch className="mr-2 h-4 w-4" />
                    View Imported Data
                  </Link>
                </DropdownMenuItem>
                {job.state === "waiting_for_review" && (
                  <>
                    <ApproveMenuItems
                      dataTableName={job.data_table_name}
                      onApprove={(rows) =>
                        handleApproveReject({ approve: rows })
                      }
                    />
                    <DropdownMenuItem
                      className="text-red-600"
                      onClick={() => handleApproveReject("rejected")}
                    >
                      <ThumbsDown className="mr-2 h-4 w-4" />
                      Reject
                    </DropdownMenuItem>
                  </>
                )}
                {canCancelImportJob(job.state) && (
                  <DropdownMenuItem
                    className="text-red-600"
                    data-job-cancel=""
                    onClick={() => handleCancelJob(job.id, job.state)}
                  >
                    <CircleStop className="mr-2 h-4 w-4" />
                    Cancel
                  </DropdownMenuItem>
                )}
                <DropdownMenuItem
                  className="text-red-600"
                  onClick={async () => {
                    await handleDeleteJobs([job.id]);
                    table.toggleAllRowsSelected(false);
                  }}
                  disabled={isDeleting}
                >
                  <Trash2 className="mr-2 h-4 w-4" />
                  Delete
                </DropdownMenuItem>
              </DropdownMenuContent>
            </DropdownMenu>
          );
        },
      },
    ],
    [
      setErrorToShow,
      isDeleting,
      handleDeleteJobs,
      handleCancelJob,
      statbusUsers,
      mutate,
      timeFrames,
      dataSources,
    ]
  );

  const pageCount = useMemo(() => {
    return perPage > 0 ? Math.ceil(totalJobs / perPage) : 0;
  }, [totalJobs, perPage]);

  const { table } = useDataTable({
    data: jobsData,
    columns,
    pageCount,
    manualPagination: true,
    manualSorting: true,
    manualFiltering: true,
    debounceMs: 500,
    initialState: {
      sorting: [{ id: "id", desc: true }],
      columnVisibility: {
        expires_at: false,
      },
      // Checkbox and ID stay at the left edge, the row menu at the right, when the table scrolls.
      columnPinning: { left: ["select", "id"], right: ["actions"] },
    },
    getRowId: (row) => String(row.id),
  });

  const actionBar = (
    <DataTableActionBar table={table}>
      <DataTableActionBarSelection table={table} />
      <DataTableActionBarAction
        onClick={async () => {
          const selectedIds = table
            .getFilteredSelectedRowModel()
            .rows.map((row) => row.original.id);
          await handleDeleteJobs(selectedIds);
          table.toggleAllRowsSelected(false);
        }}
        isPending={isDeleting}
        tooltip="Delete selected jobs"
      >
        <Trash2 />
        Delete
      </DataTableActionBarAction>
    </DataTableActionBar>
  );

  if (isLoading && jobsData.length === 0) {
    return <Spinner message="Loading import jobs..." />;
  }

  if (swrError) {
    return (
      <div className="p-4 bg-red-50 border border-red-200 rounded-md text-red-700">
        Failed to load import jobs: {swrError.message}
      </div>
    );
  }

  return (
    <div className="space-y-4">
      <div className="flex items-center space-x-2">
        <Link
          href="/import"
          className="text-2xl font-semibold text-gray-500 hover:underline"
        >
          Import
        </Link>
        <ChevronRight className="h-6 w-6 text-gray-400" />
        <h1 className="text-2xl font-semibold">Jobs</h1>
      </div>
      <DataTable table={table} actionBar={actionBar}>
        <DataTableToolbar table={table} />
      </DataTable>

      <Dialog
        open={!!errorToShow}
        onOpenChange={(open) => !open && setErrorToShow(null)}
      >
        <DialogContent className="sm:max-w-[700px] max-h-[85vh] overflow-y-auto">
          <DialogHeader>
            <DialogTitle>Import Job Error</DialogTitle>
            <DialogDescription>
              The following error occurred during the import process.
            </DialogDescription>
          </DialogHeader>
          <JobErrorDisplay error={errorToShow} />
        </DialogContent>
      </Dialog>
    </div>
  );
}

// The two approvals of a job in review, each with the number of rows it processes
// (see @/components/import/ApproveRows).
function ApproveMenuItems({
  dataTableName,
  onApprove,
}: {
  dataTableName: string | null;
  onApprove: (rows: ApprovedRows) => void;
}) {
  const { data: counts } = useReviewRowCounts(dataTableName, true);
  return (
    <>
      {APPROVED_ROWS.map((rows) => (
        <DropdownMenuItem
          key={rows}
          data-approve-rows={rows}
          className={rows === "ok" ? "text-green-600" : "text-amber-600"}
          onClick={() => onApprove(rows)}
        >
          <ThumbsUp className="mr-2 h-4 w-4" />
          {approveLabel(rows, counts)}
        </DropdownMenuItem>
      ))}
    </>
  );
}
