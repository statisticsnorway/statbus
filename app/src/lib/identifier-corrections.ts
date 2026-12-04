import { getBrowserRestClient } from "@/context/RestClientStore";
import type { Tables } from "@/lib/database.types";

/**
 * Applies a finished identifier correction job to a job (public.import_job_apply_identifier_corrections):
 * a new job with that job's identifier error rows, its upload fixes written in. The job itself stays as it is.
 */
export async function applyIdentifierCorrections(
  jobId: number,
  correctionJobId: number
): Promise<Tables<"import_job">> {
  const client = await getBrowserRestClient();
  const { data, error } = await client.rpc("import_job_apply_identifier_corrections", {
    p_job_id: jobId,
    p_correction_job_id: correctionJobId,
  });
  if (error) throw new Error(error.message);
  return data as Tables<"import_job">;
}

/** A job's rows that failed on an identifier (public.import_job_identifier_error_rows). */
export async function identifierErrorRows(jobId: number): Promise<number[]> {
  const client = await getBrowserRestClient();
  const { data, error } = await client.rpc("import_job_identifier_error_rows", { p_job_id: jobId });
  if (error) throw new Error(error.message);
  return (data as number[] | null) ?? [];
}
