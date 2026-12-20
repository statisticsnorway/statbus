import { atom } from 'jotai';

export interface ImportDownloadContext {
  jobId: number;
  jobSlug: string;
  totalRows: number;
  errorCount: number;
  warningCount: number;
  /**
   * Whether the job may be analysed again (public.import_job_analyse_again): after analysis and
   * before approval. The database decides; this only says when the palette offers it
   * (canAnalyseImportJobAgain in lib/import-job-analyse-again.ts).
   */
  canAnalyseAgain: boolean;
}

export const importDownloadContextAtom = atom<ImportDownloadContext | null>(null);
