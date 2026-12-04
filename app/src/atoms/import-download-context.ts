import { atom } from 'jotai';
import type { ImportJobDownloadCounts } from '@/lib/import-download-sections';

export interface ImportDownloadContext extends ImportJobDownloadCounts {
  jobId: number;
  jobSlug: string;
  /** The job's import mode (public.import_mode): the palette offers what fits the job. */
  mode: string | null;
  state: string | null;
  /** The job it was made from (import_job.derived_from_job_id). */
  derivedFromJobId: number | null;
  derivedFromJobSlug: string | null;
}

export const importDownloadContextAtom = atom<ImportDownloadContext | null>(null);
