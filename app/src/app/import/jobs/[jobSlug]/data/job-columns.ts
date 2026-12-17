import { getBrowserRestClient } from "@/context/RestClientStore";
import {
  isJwtExpiredError,
  JwtExpiredError,
} from "@/hooks/use-swr-with-auth-refresh";

/**
 * What a job does with its data table, read from the database:
 * - steps: public.import_job_step, each step of the job with whether it runs and why;
 * - stepOfDataColumn: the job's definition_snapshot import_data_column_list, the step that owns
 *   each data column;
 * - usedDataColumns: public.import_job_column, the data column each used file column fills.
 * The data view shows a data column unless its step did not run for this job.
 */
export type JobColumnPlan = {
  steps: { stepId: number; name: string; priority: number; runs: boolean; reason: string }[];
  stepOfDataColumn: Record<string, number>;
  usedDataColumns: string[];
};

export const jobColumnPlanFetcher = async (key: string): Promise<JobColumnPlan> => {
  const client = await getBrowserRestClient();
  if (!client) throw new Error("REST client not available");
  const jobId = Number(key.split("/")[1]);

  const [steps, snapshot, fileColumns] = await Promise.all([
    client
      .from("import_job_step")
      .select("step_id, runs, reason, import_step(name, priority)")
      .eq("job_id", jobId),
    client
      .from("import_job")
      .select("data_columns:definition_snapshot->import_data_column_list")
      .eq("id", jobId)
      .single(),
    client
      .from("import_job_column")
      .select("data_column")
      .eq("job_id", jobId)
      .eq("use", "used"),
  ]);
  for (const { error } of [steps, snapshot, fileColumns]) {
    if (error) {
      if (isJwtExpiredError(error)) throw new JwtExpiredError();
      throw error;
    }
  }

  const stepOfDataColumn: Record<string, number> = {};
  const dataColumns = ((snapshot.data as { data_columns: unknown } | null)?.data_columns ??
    []) as { column_name: string; step_id: number | null }[];
  for (const c of dataColumns) {
    if (c.step_id != null) stepOfDataColumn[c.column_name] = c.step_id;
  }

  return {
    steps: (steps.data ?? []).map((s) => ({
      stepId: s.step_id,
      name: s.import_step?.name ?? String(s.step_id),
      priority: s.import_step?.priority ?? 0,
      runs: s.runs,
      reason: s.reason,
    })),
    stepOfDataColumn,
    usedDataColumns: (fileColumns.data ?? [])
      .map((c) => c.data_column)
      .filter((c): c is string => c !== null),
  };
};

/** The data columns of steps that did not run, except those a used file column fills. */
export function hiddenDataColumns(plan: JobColumnPlan | undefined): Set<string> {
  const hidden = new Set<string>();
  if (!plan) return hidden;
  const skipped = new Set(plan.steps.filter((s) => !s.runs).map((s) => s.stepId));
  const used = new Set(plan.usedDataColumns);
  for (const [column, stepId] of Object.entries(plan.stepOfDataColumn)) {
    if (skipped.has(stepId) && !used.has(column)) hidden.add(column);
  }
  return hidden;
}

/**
 * One line naming the skipped steps, grouped by equal reason, e.g.
 * "Not run: postal location, primary activity (the file has none of their columns)".
 * Empty when every step ran, as for jobs from before steps were chosen by the file.
 */
export function skippedStepsLine(plan: JobColumnPlan | undefined): string {
  if (!plan) return "";
  const byReason = new Map<string, string[]>();
  for (const s of [...plan.steps].sort((a, b) => a.priority - b.priority)) {
    if (s.runs) continue;
    const names = byReason.get(s.reason) ?? [];
    names.push(s.name.toLowerCase());
    byReason.set(s.reason, names);
  }
  if (byReason.size === 0) return "";
  const groups = [...byReason].map(([reason, names]) => {
    let phrased = reason.charAt(0).toLowerCase() + reason.slice(1);
    if (names.length > 1) phrased = phrased.replace(/\bits\b/g, "their");
    return `${names.join(", ")} (${phrased})`;
  });
  return `Not run: ${groups.join("; ")}`;
}

/**
 * The job's steps in a few words for its data page header ("3 run, 7 not run"); which did not run
 * and why is behind its (i) (skippedStepsLine).
 */
export function stepsSummary(plan: JobColumnPlan | undefined): string {
  if (!plan) return "";
  const run = plan.steps.filter((s) => s.runs).length;
  const notRun = plan.steps.length - run;
  return notRun > 0 ? `${run} run, ${notRun} not run` : `${run} run`;
}
