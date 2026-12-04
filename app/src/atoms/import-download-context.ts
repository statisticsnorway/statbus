import { atom } from 'jotai';
import type { ImportJobDownloadCounts } from '@/lib/import-download-sections';

export interface ImportDownloadContext extends ImportJobDownloadCounts {
  jobId: number;
  jobSlug: string;
  /**
   * Whether the job may be analysed again (public.import_job_analyse_again): after analysis and
   * before approval. The database decides; this only says when the palette offers it
   * (canAnalyseImportJobAgain in lib/import-job-analyse-again.ts).
   */
  canAnalyseAgain: boolean;
  /** The job's import mode (public.import_mode): the palette offers what fits the job. */
  mode: string | null;
  state: string | null;
  /** The job it was made from (import_job.derived_from_job_id). */
  derivedFromJobId: number | null;
  derivedFromJobSlug: string | null;
}

export const importDownloadContextAtom = atom<ImportDownloadContext | null>(null);
