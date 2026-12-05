"use client";

import { useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import useSWR from "swr";
import { CheckCircle2, Loader2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import { getBrowserRestClient } from "@/context/RestClientStore";
import { applyIdentifierCorrections } from "@/lib/identifier-corrections";
import { identifierChangeText } from "@/lib/identifier-change-text";
import type { ImportJobWithDetails as ImportJob } from "@/atoms/import";

interface Change {
  code: string;
  existing: string | null;
  new: string | null;
}

interface CorrectionRow {
  row_id: number;
  failed_row_raw: string | null;
  changes: Change[] | null;
}

/** "Not now" is remembered in this browser, per correction job: the palette still offers the action. */
const dismissedKey = (jobId: number) => `identifier-corrections-not-now-${jobId}`;

/**
 * On a finished identifier correction job's page: what it changed in the registry, what applying it to
 * the job it was made for would do (public.import_job_apply_identifier_corrections), and the button.
 * Once a job has been made from that job since (public.corrections_applied_job), it says so instead.
 */
export function IdentifierCorrectionApplyPanel({ job }: { job: ImportJob }) {
  const router = useRouter();
  const [applying, setApplying] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [dismissed, setDismissed] = useState(
    () => typeof window !== "undefined" && window.localStorage.getItem(dismissedKey(job.id)) === "1"
  );
  const targetId = job.derived_from_job_id;

  const applied = job.corrections_applied_job ?? null;
  const { data } = useSWR(
    targetId && job.data_table_name ? ["identifier-correction-apply", job.id, targetId] : null,
    async () => {
      const client = await getBrowserRestClient();
      const [target, rows] = await Promise.all([
        client.from("import_job").select("id, slug").eq("id", targetId!).maybeSingle(),
        client
          .from(job.data_table_name! as "import_job")
          .select("row_id, failed_row_raw, changes")
          .eq("action" as never, "use" as never)
          .order("row_id" as never),
      ]);
      return {
        target: target.data as { id: number; slug: string } | null,
        rows: (rows.data ?? []) as unknown as CorrectionRow[],
      };
    }
  );

  if (!targetId || !data?.target) return null;
  const { target, rows } = data;
  // A right value that differs from the stored one changed the registry; every right value of a line with a
  // failed row goes into that row of the copy (import.analyse_identifier_correction).
  const changed = rows.flatMap((r) =>
    (r.changes ?? []).filter((c) => c.new !== c.existing).map((c) => ({ ...c, row: r.row_id }))
  );
  const failedRows = [...new Set(rows.map((r) => r.failed_row_raw?.trim()).filter((r): r is string => !!r))];

  if (applied) {
    return (
      <div className="flex items-center gap-2 text-sm text-gray-500" data-corrections-applied>
        <CheckCircle2 className="h-4 w-4" />
        Applied to job {target.slug}:{" "}
        <Link href={`/import/jobs/${applied.slug}/data`} className="underline">
          job {applied.slug}
        </Link>
      </div>
    );
  }
  if (dismissed) return null;

  const apply = async () => {
    setApplying(true);
    setError(null);
    try {
      const newJob = await applyIdentifierCorrections(target.id, job.id);
      router.push(`/import/jobs/${newJob.slug}/data`);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
      setApplying(false);
    }
  };

  return (
    <div className="space-y-2 rounded border border-sky-300 bg-sky-50 p-3 text-sm" data-apply-corrections>
      <div className="font-semibold">
        {changed.length} {changed.length === 1 ? "identifier" : "identifiers"} changed in the registry
      </div>
      {changed.length > 0 && (
        <ul className="list-disc pl-5 font-mono text-xs">
          {changed.map((c, i) => (
            <li key={i}>
              <span className="font-sans text-gray-500">Row {c.row}:</span> {identifierChangeText(c.code, c.existing, c.new)}
            </li>
          ))}
        </ul>
      )}
      <p>
        Applying copies the rows of job <strong>{target.slug}</strong> that failed on an identifier into a new job
        {failedRows.length > 0 &&
          `, with the right values written in (${failedRows.length === 1 ? "row" : "rows"} ${failedRows.join(", ")})`}
        , and runs it. Job {target.slug} stays as it is.
      </p>
      {error && <p className="text-red-700">{error}</p>}
      <div className="flex gap-2">
        <Button size="sm" onClick={apply} disabled={applying}>
          {applying && <Loader2 className="mr-1 h-4 w-4 animate-spin" />}
          Apply corrections to job {target.slug}
        </Button>
        <Button
          size="sm"
          variant="ghost"
          onClick={() => {
            window.localStorage.setItem(dismissedKey(job.id), "1");
            setDismissed(true);
          }}
        >
          Not now
        </Button>
      </div>
    </div>
  );
}
