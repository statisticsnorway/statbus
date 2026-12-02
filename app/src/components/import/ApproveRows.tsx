"use client";

// The two approvals of a job in review (public.import_job_approved_rows): "Approve OK rows"
// processes only rows with neither error nor warning and holds back the rows with a warning;
// "Approve OK and warning rows" processes every row without an error. Each names how many rows
// it processes, counted in the job's data table: the analysed rows (action use) waiting for review.
import { getBrowserRestClient } from "@/context/RestClientStore";
import { useSWRWithAuthRefresh } from "@/hooks/use-swr-with-auth-refresh";
import { Enums } from "@/lib/database.types";

export type ApprovedRows = Enums<"import_job_approved_rows">;

// The order the buttons appear in, beside Reject.
export const APPROVED_ROWS: readonly ApprovedRows[] = ["ok", "ok_and_warning"];

export interface ReviewRowCounts {
  ok: number;
  okAndWarning: number;
}

export const approveLabel = (
  rows: ApprovedRows,
  counts: ReviewRowCounts | undefined
): string => {
  const base =
    rows === "ok" ? "Approve OK rows" : "Approve OK and warning rows";
  if (!counts) return base;
  const n = rows === "ok" ? counts.ok : counts.okAndWarning;
  return `${base} (${n.toLocaleString()})`;
};

export function useReviewRowCounts(
  dataTableName: string | null | undefined,
  inReview: boolean
) {
  return useSWRWithAuthRefresh<ReviewRowCounts, Error>(
    inReview && dataTableName ? ["review-row-counts", dataTableName] : null,
    async () => {
      const client = await getBrowserRestClient();
      // The data table is per job and outside the generated types.
      const table = dataTableName as never;
      const [all, ok] = await Promise.all([
        client
          .from(table)
          .select("row_id", { count: "exact", head: true })
          .eq("state", "analysed")
          .eq("action", "use"),
        client
          .from(table)
          .select("row_id", { count: "exact", head: true })
          .eq("state", "analysed")
          .eq("action", "use")
          .or("warnings.is.null,warnings.eq.{}"),
      ]);
      if (all.error) throw all.error;
      if (ok.error) throw ok.error;
      return { ok: ok.count ?? 0, okAndWarning: all.count ?? 0 };
    },
    { revalidateOnFocus: false },
    "ApproveRows:reviewRowCounts"
  );
}

export async function approveJob(
  jobId: number,
  rows: ApprovedRows
): Promise<void> {
  const client = await getBrowserRestClient();
  const { error } = await client
    .from("import_job")
    .update({ state: "approved", approved_rows: rows })
    .eq("id", jobId);
  if (error) throw error;
}
