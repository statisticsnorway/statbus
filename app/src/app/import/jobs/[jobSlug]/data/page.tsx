"use client";

import React from "react";
import { useParams } from "next/navigation";
import { useSWRConfig } from "swr";
import { getBrowserRestClient } from "@/context/RestClientStore";
import type { Enums } from "@/lib/database.types";
import { DataTableSkeleton } from "@/components/data-table/data-table-skeleton";
import { Skeleton } from "@/components/ui/skeleton";
import { DataTable } from "@/components/data-table/data-table";
import { DataTableToolbar } from "@/components/data-table/data-table-toolbar";
import { DataTableColumnHeader } from "@/components/data-table/data-table-column-header";
import {
  Column,
  ColumnDef,
  PaginationState,
  SortingState,
  ColumnFiltersState,
  FilterFn,
  Row,
  VisibilityState,
  useReactTable,
  getCoreRowModel,
  getFilteredRowModel,
  getPaginationRowModel,
  getSortedRowModel,
  getFacetedRowModel,
  getFacetedUniqueValues,
  getFacetedMinMaxValues,
} from "@tanstack/react-table";
import Link from "next/link";
import { Button } from "@/components/ui/button";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";
import {
  ChevronRight,
  CircleStop,
  Copy,
  ThumbsUp,
  ThumbsDown,
  TriangleAlert,
} from "lucide-react";
import { ImportJobDownloadMenu } from "@/components/import-job-download-menu";
import { importJobDownloadCounts } from "@/lib/import-download-sections";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { useAtomValue, useSetAtom } from "jotai";
import { externalIdentTypesAtom, useBaseData } from "@/atoms/base-data";
import {
  canCancelImportJob,
  cancelImportJobQuestion,
  cancelledJobText,
  rejectedJobText,
} from "@/app/import/jobs/cancel-job";
import { importDownloadContextAtom } from "@/atoms/import-download-context";
import { canAnalyseImportJobAgain } from "@/lib/import-job-analyse-again";
import { type ImportJobWithDetails as ImportJob } from "@/atoms/import";
import {
  ErrorDisplay,
  JobErrorDisplay,
  IssueHelpButton,
  issueValueText,
} from "@/components/import/ErrorDisplay";
import { issueHelpFor } from "@/lib/import-issue-help";
import {
  parseProcessingFailure,
  processingFailureMessage,
} from "@/components/import/ProcessingFailure";
import {
  APPROVED_ROWS,
  approveJob,
  approveLabel,
  useReviewRowCounts,
} from "@/components/import/ApproveRows";
import {
  useSWRWithAuthRefresh,
  isJwtExpiredError,
  JwtExpiredError,
} from "@/hooks/use-swr-with-auth-refresh";
import { statbusConfig } from "@/lib/statbus-config";
import { ImportJobDetails } from "@/app/import/components/import-job-details";
import { IdentifierCorrectionApplyPanel } from "@/components/import/identifier-correction-apply-panel";
import {
  jobColumnPlanFetcher,
  hiddenDataColumns,
  skippedStepsLine,
  stepsSummary,
  type JobColumnPlan,
} from "@/app/import/jobs/[jobSlug]/data/job-columns";
import {
  dataNotReadyMessage,
  isTableNotLoadedYet,
} from "@/app/import/jobs/[jobSlug]/data/data-readiness";
import { Spinner } from "@/components/ui/spinner";
import { MessageWithDetails } from "@/components/message/message-with-details";
import { ExemptValueAction } from "@/app/import/components/exempt-value-action";
import { usePermission } from "@/atoms/auth";

const formatNumber = (num: number | null | undefined): string => {
  if (num === null || num === undefined) return "0";
  return num.toLocaleString("nb-NO");
};

const QUALITY_FILTER_IDS = ["state", "action", "errors", "warnings"];

type ImportJobDataRow = {
  row_id: number;
  state: Enums<"import_data_state">;
  name?: string | null;
  operation?: Enums<"import_row_operation_type"> | null;
  action?: Enums<"import_row_action_type"> | null;
  errors?: Record<string, string> | null;
  warnings?: Record<string, string> | null;
  merge_status?: string | null;
  // The per-job import data table carries arbitrary source columns (plus their
  // _raw/_id derived siblings); those are addressed dynamically by column key.
  [key: string]: unknown;
};

// For manual filtering, tanstack-table's `getCanFilter()` returns true only if a `filterFn` is defined.
// The function itself is never called, but its presence (with the correct signature) is required to enable the UI.
const placeholderFilterFn: FilterFn<ImportJobDataRow> = (
  row,
  columnId,
  value,
  addMeta
) => true;

const jobFetcher = async (key: string): Promise<ImportJob> => {
  const client = await getBrowserRestClient();
  if (!client) throw new Error("REST client not available");

  const [, slug] = key.split("/");
  const { data, error } = await client
    .from("import_job")
    .select("*, import_definition(name, mode), identifier_mismatch_count, identifier_conflict_count, corrections_applied_job(id, slug), derived_from_job:derived_from_job_id(slug)")
    .eq("slug", slug)
    .single();
  if (error) {
    if (isJwtExpiredError(error)) throw new JwtExpiredError();
    throw error;
  }
  // This list view only reads import_definition.name, so the select is
  // deliberately narrower than ImportJobWithDetails' import_definition Pick.
  return data as unknown as ImportJob;
};

const dataFetcher = async (
  key: string
): Promise<{ data: ImportJobDataRow[]; count: number | null }> => {
  const client = await getBrowserRestClient();
  if (!client) throw new Error("REST client not available");

  const [, ...args] = key.split("/");
  {
    const [tableName, query] = args[0].split("?");
    const searchParams = new URLSearchParams(query);
    const page = parseInt(searchParams.get("page") || "0", 10);
    const pageSize = parseInt(searchParams.get("pageSize") || "10", 10);
    const sortingParams = searchParams.getAll("sort");

    const from = page * pageSize;
    const to = from + pageSize - 1;

    let queryBuilder = client
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- the per-job import data table name is a validated runtime string, not a member of the generated schema's relation union.
      .from(tableName as any)
      .select("*", { count: "exact" })
      .range(from, to);

    sortingParams.forEach((sort) => {
      const [id, dir] = sort.split(".");
      if (id && dir) {
        queryBuilder = queryBuilder.order(id, { ascending: dir === "asc" });
      }
    });

    const filters = new Map<string, string[]>();
    for (const [key, value] of searchParams.entries()) {
      if (key !== "page" && key !== "pageSize" && key !== "sort") {
        if (!filters.has(key)) {
          filters.set(key, []);
        }
        filters.get(key)!.push(value);
      }
    }

    filters.forEach((values, key) => {
      if (key === "errors" || key === "warnings") {
        const filterValue = values[0];
        if (filterValue === "is_null") {
          queryBuilder = queryBuilder.or(`${key}.is.null,${key}.eq.{}`);
        } else if (filterValue === "not_null") {
          queryBuilder = queryBuilder.not(key, "is", null).not(key, "eq", "{}");
        }
      } else if (["operation", "state", "action"].includes(key)) {
        if (values.length === 1 && values[0] === "not_error") {
          queryBuilder = queryBuilder.neq(key, "error");
        } else {
          queryBuilder = queryBuilder.in(key, values);
        }
      } else {
        // Text search for name, external idents, etc.
        queryBuilder = queryBuilder.ilike(key, `%${values[0]}%`);
      }
    });

    const { data, error, count } = await queryBuilder;

    if (error) {
      if (isJwtExpiredError(error)) throw new JwtExpiredError();
      throw error;
    }
    return { data: (data ?? []) as unknown as ImportJobDataRow[], count };
  }
};

/**
 * Buttons that decide what happens to the job (yr61ks): each is filled, in the colour of its
 * outcome, so Reject, Cancel import and the Approve buttons read as one kind of control.
 * Red ends the job without importing, green imports the OK rows, amber imports the OK and
 * warning rows. Outlined buttons on this page only show or open something (filters, View, Clone…).
 */
const JOB_ACTION_CLASS = {
  end: "bg-red-600 hover:bg-red-700 text-white",
  approveOk: "bg-green-600 hover:bg-green-700 text-white",
  approveWarnings: "bg-amber-600 hover:bg-amber-700 text-white",
} as const;

export default function ImportJobDataPage() {
  const params = useParams();
  const jobSlug =
    typeof params.jobSlug === "string" ? params.jobSlug : undefined;

  const { mutate } = useSWRConfig();
  const externalIdentTypes = useAtomValue(externalIdentTypesAtom);
  // An admin may exempt a value an identifier rule refused, from its cell.
  const { canAccessAdminTools } = usePermission();
  const { statbusUsers } = useBaseData();
  const setImportDownloadContext = useSetAtom(importDownloadContextAtom);

  const [pagination, setPagination] = React.useState<PaginationState>({
    pageIndex: 0,
    pageSize: 10,
  });

  const [sorting, setSorting] = React.useState<SortingState>([
    { id: "row_id", desc: false },
  ]);

  const [columnFilters, setColumnFilters] = React.useState<ColumnFiltersState>(
    []
  );
  const [columnVisibility, setColumnVisibility] =
    React.useState<VisibilityState>({});

  const {
    data: job,
    error: jobError,
    isLoading: isJobLoading,
    mutate: mutateJob,
  } = useSWRWithAuthRefresh<ImportJob, Error>(
    `import-job/${jobSlug}`,
    jobFetcher,
    undefined,
    "ImportJobDataPage:job"
  );

  const { data: reviewRowCounts } = useReviewRowCounts(
    job?.data_table_name,
    job?.state === "waiting_for_review"
  );

  // The job's steps and file columns decide which data columns this view shows
  // (see job-columns.ts).
  const { data: columnPlan } = useSWRWithAuthRefresh<JobColumnPlan, Error>(
    job?.id ? `import-job-column-plan/${job.id}` : null,
    jobColumnPlanFetcher,
    { revalidateOnFocus: false },
    "ImportJobDataPage:columnPlan"
  );
  const hiddenColumns = React.useMemo(
    () => hiddenDataColumns(columnPlan),
    [columnPlan]
  );
  const notRunLine = React.useMemo(
    () => skippedStepsLine(columnPlan),
    [columnPlan]
  );

  const tableName = job?.data_table_name;
  // Until the job has read its uploaded rows, its data table has nothing to show: the page says
  // what the job is waiting for instead (data-readiness.ts) and reads the table once it is ready.
  const notReadyMessage = dataNotReadyMessage(job?.state);
  // Job-level warnings keyed by data column (import_job.warning); see the
  // column header rendering below.
  // A processing failure is stored once on the job (import_job.error.processing_failed); the rows
  // of its batch are marked from it, not from a copy on each row.
  const processingFailure = React.useMemo(
    () => parseProcessingFailure(job?.error),
    [job?.error]
  );
  // An identifier's error in its own column (import_analyse_external_idents) is a short message;
  // the rule's full explanation (external_ident_type.rule_explanation) is behind an (i).
  const [ruleExplanations, setRuleExplanations] = React.useState<
    Record<string, string>
  >({});
  useGuardedEffect(
    () => {
      let cancelled = false;
      (async () => {
        const client = await getBrowserRestClient();
        // rule_explanation is a computed field (public.rule_explanation), not in the row type.
        const columns: string = "code, rule_explanation";
        const { data } = await client
          .from("external_ident_type")
          .select(columns)
          .not("rule_explanation", "is", null);
        if (cancelled || !data) return;
        const types = data as unknown as {
          code: string;
          rule_explanation: string;
        }[];
        setRuleExplanations(
          Object.fromEntries(
            types.map((type) => [type.code, type.rule_explanation])
          )
        );
      })();
      return () => {
        cancelled = true;
      };
    },
    [],
    "ImportJobDataPage:loadRuleExplanations"
  );
  const jobColumnWarnings = React.useMemo<Record<string, string>>(
    () => (job?.warning as Record<string, string> | null) ?? {},
    [job?.warning]
  );

  const tableDataSWRKey = React.useMemo(() => {
    if (!tableName || notReadyMessage) return null;

    const params = new URLSearchParams();
    params.append("page", pagination.pageIndex.toString());
    params.append("pageSize", pagination.pageSize.toString());
    sorting.forEach((sort) => {
      params.append("sort", `${sort.id}.${sort.desc ? "desc" : "asc"}`);
    });
    columnFilters.forEach((filter) => {
      if (Array.isArray(filter.value)) {
        filter.value.forEach((val) => params.append(filter.id, String(val)));
      } else if (filter.value) {
        params.append(filter.id, String(filter.value));
      }
    });

    return `import-data/${tableName}?${params.toString()}`;
  }, [tableName, notReadyMessage, pagination, sorting, columnFilters]);

  const {
    data: tableData,
    error: tableError,
    isLoading: isTableDataLoading,
    isValidating: isTableDataValidating,
    mutate: mutateTableData,
    isAwaitingAuthRefresh: awaitingAuthRefresh,
  } = useSWRWithAuthRefresh<
    {
      data: ImportJobDataRow[];
      count: number | null;
    },
    Error
  >(
    tableDataSWRKey,
    dataFetcher,
    {
      revalidateOnFocus: false,
      keepPreviousData: true,
      // A data table the REST API has not loaded yet is a moment away from readable: ask again soon.
      onErrorRetry: (error, _key, _config, revalidate, { retryCount }) => {
        if (isTableNotLoadedYet(error) && retryCount < 20)
          setTimeout(() => revalidate({ retryCount }), 500);
      },
    },
    "ImportJobDataPage:tableData"
  );

  useGuardedEffect(
    () => {
      if (!job?.id) return;

      const sseUrl = `/api/sse/import-jobs?ids=${job.id}&scope=updates_for_ids_only`;
      const eventSource = new EventSource(sseUrl);

      eventSource.addEventListener("heartbeat", (event) => {
        if (statbusConfig.debug) {
          const heartbeat = JSON.parse(event.data);
          console.log(`SSE Heartbeat for job ${job.id}:`, heartbeat);
        }
      });

      eventSource.onmessage = (event) => {
        try {
          if (!event.data) return;
          const ssePayload = JSON.parse(event.data);
          if (ssePayload.type === "connection_established") return;

          // If the update is for our job, revalidate SWR caches
          if (ssePayload.import_job?.id === job.id) {
            if (statbusConfig.debug) {
              console.log(
                `SSE: Job ${job.id} updated, revalidating data page.`
              );
            }

            // Optimistically update the job details from the SSE payload
            if (ssePayload.verb === "DELETE") {
              // If the job is deleted, clear the job data to show a "not found" message.
              mutate(`import-job/${jobSlug}`, null, { revalidate: false });
            } else {
              // For INSERT or UPDATE, inject the new data from the SSE payload
              mutate(`import-job/${jobSlug}`, ssePayload.import_job, {
                revalidate: false,
              });
            }

            // Revalidate the table data as it has likely changed
            if (tableDataSWRKey) {
              mutate(tableDataSWRKey);
            }
          }
        } catch (error) {
          console.error("Error processing SSE message on data page:", error);
        }
      };

      eventSource.onerror = (err) => {
        console.error(`SSE connection error for job ${job.id}:`, err);
        eventSource.close();
      };

      return () => {
        eventSource.close();
      };
    },
    [job?.id, jobSlug, tableDataSWRKey, mutate],
    "ImportJobDataPage:sseListener"
  );

  // Set download context atom for command palette; clear on unmount
  useGuardedEffect(
    () => {
      if (!job?.id || !job?.slug) return;
      setImportDownloadContext({
        jobId: job.id,
        jobSlug: job.slug,
        totalRows: job.total_rows ?? 0,
        errorCount: job.error_count ?? 0,
        warningCount: job.warning_count ?? 0,
        canAnalyseAgain: canAnalyseImportJobAgain(job),
        identifierMismatchCount: job.identifier_mismatch_count ?? 0,
        identifierConflictCount: job.identifier_conflict_count ?? 0,
        heldBackCount: job.held_back_warning_row_count ?? 0,
        mode: job.import_definition?.mode ?? null,
        state: job.state ?? null,
        derivedFromJobId: job.derived_from_job_id ?? null,
        derivedFromJobSlug: job.derived_from_job?.slug ?? null,
      });
      return () => {
        setImportDownloadContext(null);
      };
    },
    [
      job?.id,
      job?.slug,
      job?.total_rows,
      job?.error_count,
      job?.warning_count,
      job?.state,
      job?.processing_start_at,
      job?.changes_approved_at,
      job?.identifier_mismatch_count,
      job?.identifier_conflict_count,
      job?.held_back_warning_row_count,
      job?.import_definition?.mode,
      job?.derived_from_job_id,
      job?.derived_from_job?.slug,
      setImportDownloadContext,
    ],
    "ImportJobDataPage:downloadContext"
  );

  const pageCount = React.useMemo(() => {
    return tableData?.count != null
      ? Math.ceil(tableData.count / pagination.pageSize)
      : -1;
  }, [tableData?.count, pagination.pageSize]);

  const columns = React.useMemo<ColumnDef<ImportJobDataRow>[]>(() => {
    const operationOptions = [
      { label: "insert", value: "insert" },
      { label: "update", value: "update" },
    ];
    const stateOptions = [
      { label: "pending", value: "pending" },
      { label: "analysing", value: "analysing" },
      { label: "analysed", value: "analysed" },
      { label: "processing", value: "processing" },
      { label: "processed", value: "processed" },
      { label: "error", value: "error" },
    ];
    const actionOptions = [
      { label: "use", value: "use" },
      { label: "skip", value: "skip" },
      { label: "hold", value: "hold" },
    ];

    const externalIdentCodes = externalIdentTypes
      .map((e) => e.code)
      .filter((c): c is string => c !== null);
    const preferredOrder = [
      "row_id",
      "operation",
      "state",
      "action",
      "errors",
      "warnings",
      "merge_status",
      ...externalIdentCodes,
      "name",
    ];
    const allKeys = new Set<string>();

    if (tableData?.data) {
      tableData.data.forEach((row) => {
        Object.keys(row).forEach((key) => {
          if (!hiddenColumns.has(key)) allKeys.add(key);
        });
      });
    }

    const baseKeys = new Set<string>();
    allKeys.forEach((key) => {
      const activityMatch = key.match(/^(.*_activity)_category_code_raw$/);
      if (activityMatch) {
        baseKeys.add(activityMatch[1]); // e.g. primary_activity
      } else if (
        key.match(/^.*_activity_category_id$/) &&
        allKeys.has(key.replace("_category_id", "_category_code_raw"))
      ) {
        baseKeys.add(key.replace("_category_id", ""));
      } else if (
        key.match(/^.*_activity_id$/) &&
        allKeys.has(key.replace("_id", "_category_code_raw"))
      ) {
        baseKeys.add(key.replace("_id", ""));
      } else if (key.endsWith("_path_raw")) {
        baseKeys.add(key.slice(0, -9)); // e.g. 'tag' from 'tag_path_raw'
      } else if (
        key.endsWith("_path") &&
        allKeys.has(key.slice(0, -5) + "_path_raw")
      ) {
        baseKeys.add(key.slice(0, -5));
      } else if (key.endsWith("_code_raw")) {
        baseKeys.add(key.slice(0, -9)); // e.g. 'sector' from 'sector_code_raw'
      } else if (
        key.endsWith("_id") &&
        (allKeys.has(key.slice(0, -3) + "_code_raw") ||
          allKeys.has(key.slice(0, -3) + "_path_raw"))
      ) {
        baseKeys.add(key.slice(0, -3));
      } else {
        baseKeys.add(key.replace(/_raw$/, "")); // This handles `name`/`name_raw` and standalone keys like `operation`
      }
    });

    let sortedBaseKeys = Array.from(baseKeys);

    sortedBaseKeys.sort((a, b) => {
      const aIndex = preferredOrder.indexOf(a);
      const bIndex = preferredOrder.indexOf(b);
      const aPos = aIndex === -1 ? preferredOrder.length : aIndex;
      const bPos = bIndex === -1 ? preferredOrder.length : bIndex;
      if (aPos !== bPos) return aPos - bPos;
      return a.localeCompare(b);
    });

    const finalColumns = sortedBaseKeys.map((baseKey) => {
      const rawKey = `${baseKey}_raw`;
      const codeRawKey = `${baseKey}_code_raw`;
      const idKey = `${baseKey}_id`;
      const pathKey = `${baseKey}_path`;
      const pathRawKey = `${baseKey}_path_raw`;
      const activityCategoryCodeRawKey = `${baseKey}_category_code_raw`;
      const activityCategoryIdKey = `${baseKey}_category_id`;

      const hasPlain = allKeys.has(baseKey);
      const hasRaw = allKeys.has(rawKey);
      const hasCodeRaw = allKeys.has(codeRawKey);
      const hasId = allKeys.has(idKey);
      const hasPath = allKeys.has(pathKey);
      const hasPathRaw = allKeys.has(pathRawKey);
      const hasActivityCategoryCodeRaw = allKeys.has(
        activityCategoryCodeRawKey
      );
      const hasActivityCategoryId = allKeys.has(activityCategoryIdKey);

      const headerText = baseKey
        .replace(/_/g, " ")
        .replace(/\b\w/g, (c) => c.toUpperCase());

      // import_job.warning is keyed by data column, like the row warnings. A
      // job uploaded before its file's columns were listed (public.import_job_column)
      // can carry a warning for a column its definition did not map; the header
      // shows it and greys the column.
      const columnWarning =
        jobColumnWarnings[rawKey] ?? jobColumnWarnings[baseKey];

      const columnBase = {
        id: baseKey, // Default ID, will be overridden for filters
        header: ({ column }: { column: Column<ImportJobDataRow, unknown> }) =>
          columnWarning ? (
            <div className="flex items-center gap-1">
              <DataTableColumnHeader column={column} title={headerText} />
              <Popover>
                <PopoverTrigger asChild>
                  <button
                    type="button"
                    className="rounded p-0.5 text-amber-600 hover:bg-amber-100"
                    aria-label={`Warning for ${headerText}`}
                  >
                    <TriangleAlert className="h-4 w-4 shrink-0" />
                  </button>
                </PopoverTrigger>
                <PopoverContent className="w-72 border-amber-300 bg-amber-50 text-sm text-amber-800">
                  {columnWarning}
                </PopoverContent>
              </Popover>
            </div>
          ) : (
            <DataTableColumnHeader column={column} title={headerText} />
          ),
      };

      // The data columns this table column shows: a row warning keyed by one of them is about
      // this column (warnings are keyed by data column, e.g. physical_region_code_raw).
      const columnDataKeys = [
        baseKey,
        rawKey,
        codeRawKey,
        idKey,
        pathKey,
        pathRawKey,
        activityCategoryCodeRawKey,
        activityCategoryIdKey,
      ];

      const cellContent = (row: Row<ImportJobDataRow>) => {
        // An ignored column's values were not imported: show them in the
        // warning style, with the column warning as tooltip.
        if (columnWarning) {
          const ignoredValue = row.original[rawKey as keyof ImportJobDataRow];
          if (
            ignoredValue === undefined ||
            ignoredValue === null ||
            ignoredValue === ""
          ) {
            return null;
          }
          return (
            <span
              className="inline-block rounded border border-amber-300 bg-amber-50 px-1.5 text-xs text-amber-700"
              title={columnWarning}
            >
              {String(ignoredValue)}
            </span>
          );
        }
        const plainValue = hasPlain
          ? row.original[baseKey as keyof ImportJobDataRow]
          : undefined;
        const rawValue = hasRaw
          ? row.original[rawKey as keyof ImportJobDataRow]
          : undefined;
        const codeRawValue = hasCodeRaw
          ? row.original[codeRawKey as keyof ImportJobDataRow]
          : undefined;
        const idValue = hasId
          ? row.original[idKey as keyof ImportJobDataRow]
          : undefined;
        const pathValue = hasPath
          ? row.original[pathKey as keyof ImportJobDataRow]
          : undefined;
        const pathRawValue = hasPathRaw
          ? row.original[pathRawKey as keyof ImportJobDataRow]
          : undefined;
        const activityCategoryCodeRawValue = hasActivityCategoryCodeRaw
          ? row.original[activityCategoryCodeRawKey as keyof ImportJobDataRow]
          : undefined;
        const activityCategoryIdValue = hasActivityCategoryId
          ? row.original[activityCategoryIdKey as keyof ImportJobDataRow]
          : undefined;

        const renderSingleValue = (val: unknown, className: string = "") => {
          if (val === undefined || val === null) return null;
          let displayValue;
          if (typeof val === "object") {
            displayValue = JSON.stringify(val);
          } else {
            displayValue = String(val);
          }
          return (
            <div
              className={`text-xs truncate ${className}`}
              title={displayValue}
            >
              {displayValue}
            </div>
          );
        };

        // Special handling for errors and warnings columns
        if (baseKey === "errors") {
          const errorsValue = row.original.errors;
          if (
            !errorsValue ||
            (typeof errorsValue === "object" &&
              Object.keys(errorsValue).length === 0)
          ) {
            return <span className="text-gray-400 text-xs">-</span>;
          }
          return <ErrorDisplay errors={errorsValue} variant="errors" />;
        }

        if (baseKey === "warnings") {
          const warningsValue = row.original.warnings;
          if (
            !warningsValue ||
            (typeof warningsValue === "object" &&
              Object.keys(warningsValue).length === 0)
          ) {
            return <span className="text-gray-400 text-xs">-</span>;
          }
          return <ErrorDisplay errors={warningsValue} variant="warnings" />;
        }

        if (hasActivityCategoryCodeRaw) {
          return (
            <div className="flex items-center space-x-2">
              <div>
                {renderSingleValue(activityCategoryCodeRawValue)}
                {renderSingleValue(activityCategoryIdValue, "text-gray-500")}
              </div>
              <div>{renderSingleValue(idValue, "text-gray-500")}</div>
            </div>
          );
        }

        if (hasPathRaw) {
          return (
            <div>
              {renderSingleValue(pathRawValue)}
              {renderSingleValue(pathValue, "text-gray-500")}
              {renderSingleValue(idValue, "text-gray-500")}
            </div>
          );
        }

        if (hasCodeRaw) {
          return (
            <div>
              {renderSingleValue(codeRawValue)}
              {renderSingleValue(idValue, "text-gray-500")}
            </div>
          );
        }

        if (!hasRaw && !hasPlain) return null;

        if (!hasRaw) return renderSingleValue(plainValue);
        if (!hasPlain) return renderSingleValue(rawValue);

        // If values are the same, show only one.
        if (String(rawValue) === String(plainValue)) {
          return renderSingleValue(rawValue);
        }

        // Paired field: raw over processed, processed is gray
        return (
          <div>
            {renderSingleValue(rawValue)}
            {renderSingleValue(plainValue, "text-gray-500")}
          </div>
        );
      };

      // A row's warnings are keyed by the data column they are about; a missing value has an
      // empty value (import_analyse_location stores a missing region as
      // {"physical_region_code_raw": null}). That column's cell is marked in that row. The header
      // is not: its triangle is the job's column warning (a file column not imported).
      const columnCell = ({ row }: { row: Row<ImportJobDataRow> }) => {
        const content = cellContent(row);
        if (baseKey === "warnings" || baseKey === "errors") return content;
        // The rows of the batch processing stopped in: their Row Id opens the job's message.
        if (
          baseKey === "row_id" &&
          processingFailure &&
          row.original.batch_seq === processingFailure.batch_seq
        ) {
          return (
            <div
              data-row-processing-failed
              className="-mx-1 flex min-h-5 items-center gap-1 rounded border border-red-300 bg-red-50 px-1"
            >
              <div className="min-w-0">{content}</div>
              <Popover>
                <PopoverTrigger asChild>
                  <button
                    type="button"
                    className="rounded p-0.5 text-red-600 hover:bg-red-100"
                    aria-label="Processing stopped in this row's batch"
                  >
                    <TriangleAlert className="h-4 w-4 shrink-0" />
                  </button>
                </PopoverTrigger>
                <PopoverContent className="w-96 border-red-300 bg-red-50 text-sm text-red-800">
                  {processingFailureMessage(processingFailure, job?.total_rows)}
                </PopoverContent>
              </Popover>
            </div>
          );
        }
        // A row's errors are keyed the same way (import_analyse_date_consistency writes
        // birth_date_raw, death_date_raw, valid_from_raw, valid_to_raw): the cell they are
        // about shows a triangle that opens the message.
        const rowErrors = row.original.errors;
        const errored =
          rowErrors && typeof rowErrors === "object"
            ? columnDataKeys.filter((k) => k in rowErrors)
            : [];
        if (errored.length > 0) {
          return (
            <div
              data-cell-error
              className="-mx-1 flex min-h-5 items-center gap-1 rounded border border-red-300 bg-red-50 px-1"
            >
              <div className="min-w-0">{content}</div>
              <Popover>
                <PopoverTrigger asChild>
                  <button
                    type="button"
                    className="rounded p-0.5 text-red-600 hover:bg-red-100"
                    aria-label={`Error for ${headerText}`}
                  >
                    <TriangleAlert className="h-4 w-4 shrink-0" />
                  </button>
                </PopoverTrigger>
                <PopoverContent className="w-80 border-red-300 bg-red-50 text-sm text-red-800">
                  {errored.map((k) => {
                    const identCode = k.replace(/_raw$/, "");
                    const identType = ruleExplanations[identCode]
                      ? externalIdentTypes.find(
                          (type) => type.code === identCode
                        )
                      : undefined;
                    const value = row.original[k as keyof ImportJobDataRow];
                    const message = issueValueText(rowErrors![k]);
                    const help = issueHelpFor(message);
                    return (
                      <div key={k} className="grid gap-2">
                        <p className="[overflow-wrap:anywhere]">
                          <MessageWithDetails
                            message={message}
                            details={ruleExplanations[identCode]}
                          />
                        </p>
                        {help && <IssueHelpButton help={help} message={message} />}
                        {canAccessAdminTools &&
                          identType?.id != null &&
                          typeof value === "string" &&
                          value !== "" && (
                            <ExemptValueAction
                              typeId={identType.id}
                              value={value}
                            />
                          )}
                      </div>
                    );
                  })}
                </PopoverContent>
              </Popover>
            </div>
          );
        }
        const rowWarnings = row.original.warnings;
        const warned =
          rowWarnings && typeof rowWarnings === "object"
            ? columnDataKeys.filter((k) => k in rowWarnings)
            : [];
        if (warned.length === 0) return content;
        // Marked as an errored cell is, in amber: the triangle opens the message, and a
        // missing value reads "missing".
        return (
          <div
            data-cell-warning
            className="-mx-1 flex min-h-5 items-center gap-1 rounded border border-amber-300 bg-amber-50 px-1"
          >
            <div className="min-w-0">
              {content ?? (
                <span className="text-xs text-amber-700">missing</span>
              )}
            </div>
            <Popover>
              <PopoverTrigger asChild>
                <button
                  type="button"
                  className="rounded p-0.5 text-amber-600 hover:bg-amber-100"
                  aria-label={`Warning for ${headerText}`}
                >
                  <TriangleAlert className="h-4 w-4 shrink-0" />
                </button>
              </PopoverTrigger>
              <PopoverContent className="w-80 border-amber-300 bg-amber-50 text-sm text-amber-800">
                {warned.map((k) => (
                  <p key={k}>{issueValueText(rowWarnings![k])}</p>
                ))}
              </PopoverContent>
            </Popover>
          </div>
        );
      };

      const columnDef: ColumnDef<ImportJobDataRow> = {
        ...columnBase,
        cell: columnCell,
        enableSorting: true,
        enableHiding: baseKey !== "row_id",
        ...(baseKey === "row_id" ? { size: 80 } : {}),
      };

      // Enable text filtering on any field with a `_raw` version, name, external IDs, and special composite fields.
      // Filtering was "lost" because the condition was too specific and missed generic `_raw` fields.
      if (
        hasRaw ||
        baseKey === "name" ||
        externalIdentCodes.includes(baseKey) ||
        hasCodeRaw ||
        hasPathRaw ||
        hasActivityCategoryCodeRaw
      ) {
        // For filtering, we must use the column that holds the raw text (e.g., `name_raw` instead of `name`).
        // The `id` is used by the fetcher to query the correct database column.
        columnDef.id = hasRaw
          ? rawKey
          : hasCodeRaw
            ? codeRawKey
            : hasPathRaw
              ? pathRawKey
              : hasActivityCategoryCodeRaw
                ? activityCategoryCodeRawKey
                : baseKey;
        columnDef.enableColumnFilter = true;
        // The `getCanFilter()` method on the column instance checks for the presence of a `filterFn`.
        // Even with manual filtering, this function needs to exist for the UI to show the filter input.
        // Since filtering is manual, the function itself is never called.
        columnDef.filterFn = placeholderFilterFn;
        columnDef.meta = {
          label: headerText,
          variant: "text",
          placeholder: `Filter by ${baseKey.replace(/_/g, " ")}...`,
          isPrimary: baseKey === "name",
        };
      }

      if (["operation", "state", "action"].includes(baseKey)) {
        columnDef.enableColumnFilter = true;
        columnDef.filterFn = placeholderFilterFn;
        columnDef.meta = {
          label: headerText,
          variant: "multiSelect",
          options:
            baseKey === "operation"
              ? operationOptions
              : baseKey === "state"
                ? stateOptions
                : actionOptions,
          isPrimary: true,
        };
      }

      if (["errors", "warnings"].includes(baseKey)) {
        columnDef.enableColumnFilter = true;
        columnDef.filterFn = placeholderFilterFn;
        columnDef.meta = {
          label: headerText,
          variant: "select",
          options: [
            { label: "Has value", value: "not_null" },
            { label: "Is empty", value: "is_null" },
          ],
        };
      }

      return columnDef;
    });

    return finalColumns;
  }, [
    tableData?.data,
    externalIdentTypes,
    jobColumnWarnings,
    hiddenColumns,
    processingFailure,
    job?.total_rows,
    ruleExplanations,
    canAccessAdminTools,
  ]);

  const table = useReactTable({
    data: tableData?.data ?? [],
    columns,
    pageCount,
    // Row Id stays at the left edge while the wide table scrolls.
    initialState: { columnPinning: { left: ["row_id"] } },
    state: {
      pagination,
      sorting,
      columnFilters,
      columnVisibility,
    },
    enableFilters: true,
    enableColumnFilters: true,
    enableRowSelection: true,
    onPaginationChange: setPagination,
    onSortingChange: setSorting,
    onColumnFiltersChange: setColumnFilters,
    onColumnVisibilityChange: setColumnVisibility,
    getRowId: (row) => String(row.row_id),
    manualPagination: true,
    manualSorting: true,
    manualFiltering: true,
    // The following options were previously supplied by the useDataTable hook
    getCoreRowModel: getCoreRowModel(),
    getFilteredRowModel: getFilteredRowModel(),
    getPaginationRowModel: getPaginationRowModel(),
    getSortedRowModel: getSortedRowModel(),
    getFacetedRowModel: getFacetedRowModel(),
    getFacetedUniqueValues: getFacetedUniqueValues(),
    getFacetedMinMaxValues: getFacetedMinMaxValues(),
  });

  const isLoading =
    isJobLoading || (isTableDataLoading && !tableData) || awaitingAuthRefresh;

  // Check if ok filter is active (quality-based: no errors, no warnings, not error state)
  const isOkFilterActive = React.useMemo(() => {
    const stateFilter = columnFilters.find((f) => f.id === "state");
    const errorsFilter = columnFilters.find((f) => f.id === "errors");
    const warningsFilter = columnFilters.find((f) => f.id === "warnings");
    return (
      Array.isArray(stateFilter?.value) &&
      stateFilter.value[0] === "not_error" &&
      Array.isArray(errorsFilter?.value) &&
      errorsFilter.value[0] === "is_null" &&
      Array.isArray(warningsFilter?.value) &&
      warningsFilter.value[0] === "is_null"
    );
  }, [columnFilters]);

  // Check if error filter is active
  const isErrorFilterActive = React.useMemo(() => {
    const stateFilter = columnFilters.find((f) => f.id === "state");
    if (!stateFilter || !Array.isArray(stateFilter.value)) return false;
    return (
      stateFilter.value.includes("error") && stateFilter.value.length === 1
    );
  }, [columnFilters]);

  // Check if warning filter is active
  const isWarningFilterActive = React.useMemo(() => {
    const warningsFilter = columnFilters.find((f) => f.id === "warnings");
    return (
      Array.isArray(warningsFilter?.value) &&
      warningsFilter.value[0] === "not_null"
    );
  }, [columnFilters]);

  // Rows held back by a review that approved only the OK rows: action hold
  // (public.import_row_action_type, counted by public.import_job.held_back_warning_row_count).
  const isHeldBackFilterActive = React.useMemo(() => {
    const actionFilter = columnFilters.find((f) => f.id === "action");
    return (
      Array.isArray(actionFilter?.value) &&
      actionFilter.value.length === 1 &&
      actionFilter.value[0] === "hold"
    );
  }, [columnFilters]);

  const toggleHeldBackFilter = React.useCallback(() => {
    setColumnFilters((prev) => {
      const newFilters = prev.filter((f) => !QUALITY_FILTER_IDS.includes(f.id));
      if (isHeldBackFilterActive) return newFilters;
      return [...newFilters, { id: "action", value: ["hold"] }];
    });
  }, [isHeldBackFilterActive]);

  // Toggle ok-only filter (clears error and warning filters)
  const toggleOkFilter = React.useCallback(() => {
    setColumnFilters((prev) => {
      if (isOkFilterActive) {
        return prev.filter((f) => !QUALITY_FILTER_IDS.includes(f.id));
      } else {
        const newFilters = prev.filter(
          (f) => !QUALITY_FILTER_IDS.includes(f.id)
        );
        return [
          ...newFilters,
          { id: "state", value: ["not_error"] },
          { id: "errors", value: ["is_null"] },
          { id: "warnings", value: ["is_null"] },
        ];
      }
    });
  }, [isOkFilterActive]);

  // Toggle error-only filter (clears ok and warning filters)
  const toggleErrorFilter = React.useCallback(() => {
    setColumnFilters((prev) => {
      if (isErrorFilterActive) {
        return prev.filter((f) => !QUALITY_FILTER_IDS.includes(f.id));
      } else {
        const newFilters = prev.filter(
          (f) => !QUALITY_FILTER_IDS.includes(f.id)
        );
        return [
          ...newFilters,
          { id: "state", value: ["error"] },
          { id: "errors", value: ["not_null"] },
        ];
      }
    });
  }, [isErrorFilterActive]);

  // Toggle warning-only filter (clears ok and error filters)
  const toggleWarningFilter = React.useCallback(() => {
    setColumnFilters((prev) => {
      if (isWarningFilterActive) {
        return prev.filter((f) => !QUALITY_FILTER_IDS.includes(f.id));
      } else {
        const newFilters = prev.filter(
          (f) => !QUALITY_FILTER_IDS.includes(f.id)
        );
        return [...newFilters, { id: "warnings", value: ["not_null"] }];
      }
    });
  }, [isWarningFilterActive]);

  // Show error (JWT errors are automatically suppressed while refreshing by the hook)
  if (jobError) {
    return (
      <div className="p-4 bg-red-50 border border-red-200 rounded-md text-red-700">
        Failed to load import job details: {jobError.message}
      </div>
    );
  }

  if (isLoading) {
    const skeletonColumnCount = 7 + (externalIdentTypes?.length ?? 2);
    const skeletonFilterCount = 6 + (externalIdentTypes?.length ?? 2);
    return (
      <div className="space-y-4">
        <div>
          <div className="flex items-center space-x-2">
            <Link
              href="/import"
              className="text-2xl font-semibold text-gray-500 hover:underline"
            >
              Import
            </Link>
            <ChevronRight className="h-6 w-6 text-gray-400" />
            <Link
              href="/import/jobs"
              className="text-2xl font-semibold text-gray-500 hover:underline"
            >
              Jobs
            </Link>
            <ChevronRight className="h-6 w-6 text-gray-400" />
            <h1 className="text-2xl font-semibold">Data for Job: {jobSlug}</h1>
          </div>
          <Skeleton className="mt-1 h-5 w-1/2" />
        </div>
        <DataTableSkeleton
          columnCount={skeletonColumnCount}
          filterCount={skeletonFilterCount}
          rowCount={pagination.pageSize}
        />
      </div>
    );
  }

  if (!job) {
    return (
      <div className="p-4 bg-yellow-50 border border-yellow-200 rounded-md text-yellow-800">
        Import job with slug &quot;{jobSlug}&quot; not found.
      </div>
    );
  }

  return (
    <div className="space-y-4">
      {/* Heading, then one line summarising the job (ImportJobDetails). */}
      <div className="min-w-0">
        <div className="flex items-center space-x-2">
          <Link
            href="/import"
            className="text-2xl font-semibold text-gray-500 hover:underline"
          >
            Import
          </Link>
          <ChevronRight className="h-6 w-6 text-gray-400" />
          <Link
            href="/import/jobs"
            className="text-2xl font-semibold text-gray-500 hover:underline"
          >
            Jobs
          </Link>
          <ChevronRight className="h-6 w-6 text-gray-400" />
          <h1 className="text-2xl font-semibold">Data for Job: {job.id}</h1>
        </div>
        <ImportJobDetails
          job={job}
          definition={job.import_definition ?? null}
          className="mt-1"
          showTable
          dateFormat={job.date_format}
          steps={columnPlan ? { summary: stepsSummary(columnPlan), notRun: notRunLine } : undefined}
        />
      </div>

      {/* Cancel a job that has not ended (hzxry8, gvbvh2); a cancelled job says who cancelled it
          and offers Clone, the way to run it again. */}
      {canCancelImportJob(job.state) && (
        <div className="flex items-center justify-end">
          <Button
            size="sm"
            className={JOB_ACTION_CLASS.end}
            data-job-cancel=""
            onClick={async () => {
              if (!window.confirm(cancelImportJobQuestion(job.state))) return;
              const client = await getBrowserRestClient();
              const { error } = await client.rpc("import_job_stop", {
                job_id: job.id,
              });
              if (error) {
                console.error("Cancel failed:", error);
                alert(`Error: ${error.message}`);
              }
              mutateJob();
            }}
          >
            <CircleStop className="mr-1 h-4 w-4" />
            Cancel import
          </Button>
        </div>
      )}
      {job.state === "stopped" && (
        <div
          className="flex flex-wrap items-center gap-3 p-3 bg-gray-50 border border-gray-200 rounded-lg text-sm"
          data-job-cancelled=""
        >
          <span className="flex-grow">
            {cancelledJobText(
              statbusUsers.find((user) => user.id === job.stopped_by_user_id)
                ?.display_name,
              job.imported_rows
            )}
            . To run it again, clone it.
          </span>
          {/* The command palette on this page clones the job (its Clone items). */}
          <Button
            variant="outline"
            size="sm"
            data-job-clone=""
            onClick={() =>
              document.dispatchEvent(new Event("toggle-command-palette"))
            }
          >
            <Copy className="mr-1 h-4 w-4" />
            Clone…
          </Button>
        </div>
      )}

      {/* A rejected job says who rejected it and when, as a cancelled job does, and offers Clone,
          the way to run it again (nzp2qd). It ends in state finished; changes_rejected_at marks it. */}
      {job.changes_rejected_at && (
        <div
          className="flex flex-wrap items-center gap-3 p-3 bg-gray-50 border border-gray-200 rounded-lg text-sm"
          data-job-rejected=""
        >
          <span className="flex-grow">
            {rejectedJobText(
              statbusUsers.find((user) => user.id === job.rejected_by_user_id)
                ?.display_name,
              job.changes_rejected_at
            )}
            . Nothing was imported. To run it again, clone it.
          </span>
          <Button
            variant="outline"
            size="sm"
            data-job-clone=""
            onClick={() =>
              document.dispatchEvent(new Event("toggle-command-palette"))
            }
          >
            <Copy className="mr-1 h-4 w-4" />
            Clone…
          </Button>
        </div>
      )}

      {/* Approve/Reject bar for review workflow */}
      {job.state === "waiting_for_review" && (
        <div className="flex flex-wrap items-center gap-3 p-3 bg-amber-50 border border-amber-200 rounded-lg">
          <span className="text-sm font-medium text-amber-800 flex-grow">
            This job is waiting for your review.
          </span>
          <Button
            size="sm"
            className={JOB_ACTION_CLASS.end}
            onClick={async () => {
              const client = await getBrowserRestClient();
              const { error } = await client
                .from("import_job")
                .update({ state: "rejected" })
                .eq("id", job.id);
              if (error) {
                console.error("Reject failed:", error);
                alert(`Error: ${error.message}`);
              } else {
                mutateJob();
              }
            }}
          >
            <ThumbsDown className="mr-1 h-4 w-4" />
            Reject
          </Button>
          {APPROVED_ROWS.map((rows) => (
            <Button
              key={rows}
              size="sm"
              data-approve-rows={rows}
              className={
                rows === "ok"
                  ? JOB_ACTION_CLASS.approveOk
                  : JOB_ACTION_CLASS.approveWarnings
              }
              onClick={async () => {
                try {
                  await approveJob(job.id, rows);
                  mutateJob();
                } catch (error: unknown) {
                  console.error("Approve failed:", error);
                  alert(
                    `Error: ${error instanceof Error ? error.message : String(error)}`
                  );
                }
              }}
            >
              <ThumbsUp className="mr-1 h-4 w-4" />
              {approveLabel(rows, reviewRowCounts)}
            </Button>
          ))}
        </div>
      )}

      {tableError && !isTableNotLoadedYet(tableError) && (
        <div className="p-4 bg-red-50 border border-red-200 rounded-md text-red-700">
          Failed to load table data: {tableError.message}
        </div>
      )}

      {notReadyMessage && (
        <div data-import-data-not-ready>
          <Spinner message={notReadyMessage} className="py-12" />
        </div>
      )}

      {job?.state === "failed" && job.error && (
        // A failed job says why: dates not in the job's form (vtz970) fail it before anything is imported; a
        // processing failure (import_job.error.processing_failed) keeps the batches before it imported.
        <div
          className="rounded border border-red-200 bg-red-50 p-3"
          data-import-job-failed
        >
          <JobErrorDisplay error={job.error} totalRows={job.total_rows} />
        </div>
      )}

      {job?.import_definition?.mode === "identifier_correction" && job.state === "finished" && (
        <IdentifierCorrectionApplyPanel job={job} />
      )}

      {!notReadyMessage && columns.length > 0 && (
        <DataTable
          table={table}
          isValidating={isTableDataValidating}
          getRowClassName={(row: ImportJobDataRow) => {
            // Highlight rows with errors or invalid codes
            const hasErrors =
              row.errors &&
              typeof row.errors === "object" &&
              Object.keys(row.errors).length > 0;
            const hasWarnings =
              row.warnings &&
              typeof row.warnings === "object" &&
              Object.keys(row.warnings).length > 0;
            const state = row.state;

            if (state === "error") {
              return "bg-red-50/50 hover:bg-red-100/50";
            }
            if (hasErrors) {
              return "bg-red-50/30 hover:bg-red-100/30";
            }
            if (hasWarnings) {
              return "bg-amber-50/30 hover:bg-amber-100/30";
            }
            return undefined;
          }}
        >
          <DataTableToolbar table={table}>
            {(() => {
              const okCount =
                (job?.total_rows ?? 0) -
                (job?.error_count ?? 0) -
                (job?.warning_count ?? 0);
              return okCount > 0 ? (
                <Button
                  variant={isOkFilterActive ? "default" : "outline"}
                  size="sm"
                  className={
                    isOkFilterActive
                      ? "h-8 bg-green-600 hover:bg-green-700 text-white"
                      : "h-8 border-dashed text-green-700 hover:bg-green-50"
                  }
                  onClick={toggleOkFilter}
                >
                  <span className="font-mono">{formatNumber(okCount)}</span>
                  &nbsp;ok
                </Button>
              ) : null;
            })()}
            {(job?.warning_count ?? 0) > 0 && (
              <>
                <Button
                  variant={isWarningFilterActive ? "default" : "outline"}
                  size="sm"
                  className={
                    isWarningFilterActive
                      ? "h-8 bg-amber-500 hover:bg-amber-600 text-white"
                      : "h-8 border-dashed text-amber-600 hover:bg-amber-50"
                  }
                  onClick={toggleWarningFilter}
                >
                  <span className="font-mono">
                    {formatNumber(job?.warning_count)}
                  </span>
                  &nbsp;warn
                </Button>
              </>
            )}
            {(job?.held_back_warning_row_count ?? 0) > 0 && (
              <>
                <Button
                  variant={isHeldBackFilterActive ? "default" : "outline"}
                  size="sm"
                  data-held-back-filter
                  className={
                    isHeldBackFilterActive
                      ? "h-8 bg-slate-600 hover:bg-slate-700 text-white"
                      : "h-8 border-dashed text-slate-700 hover:bg-slate-50"
                  }
                  onClick={toggleHeldBackFilter}
                >
                  <span className="font-mono">
                    {formatNumber(job?.held_back_warning_row_count)}
                  </span>
                  &nbsp;held back
                </Button>
              </>
            )}
            {(job?.error_count ?? 0) > 0 && (
              <>
                <Button
                  variant={isErrorFilterActive ? "default" : "outline"}
                  size="sm"
                  className={
                    isErrorFilterActive
                      ? "h-8 bg-red-600 hover:bg-red-700 text-white"
                      : "h-8 border-dashed text-red-600 hover:bg-red-50"
                  }
                  onClick={toggleErrorFilter}
                >
                  <span className="font-mono">
                    {formatNumber(job?.error_count)}
                  </span>
                  &nbsp;err
                </Button>
              </>
            )}
            {/* One Download for every kind of rows the job has (6xfw8b); the command palette
                lists the same under Download job. */}
            {job?.slug && (
              <ImportJobDownloadMenu
                slug={job.slug}
                counts={importJobDownloadCounts(job)}
                className="h-8"
              />
            )}
          </DataTableToolbar>
        </DataTable>
      )}
    </div>
  );
}
