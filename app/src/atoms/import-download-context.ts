import { atom } from 'jotai';
import type { ImportJobDownloadCounts } from '@/lib/import-download-sections';

export interface ImportDownloadContext extends ImportJobDownloadCounts {
  jobId: number;
  jobSlug: string;
}

export const importDownloadContextAtom = atom<ImportDownloadContext | null>(null);
