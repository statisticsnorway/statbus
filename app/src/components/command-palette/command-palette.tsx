"use client";

import React, { useState } from "react";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import { useRouter } from "next/navigation";
import { useSWRConfig } from "swr";
import { ResetConfirmationDialog } from "./reset-confirmation-dialog";
import {
  RecalculateAllConfirmationDialog,
  SHOW_RECALCULATE_ALL_DIALOG_EVENT,
} from "./recalculate-all-confirmation-dialog";
import { useAuth, usePermission } from "@/atoms/auth";
import { useSetAtom, useAtomValue } from "jotai";
import { debugInspectorVisibleAtom } from "@/atoms/app";
import { importDownloadContextAtom } from "@/atoms/import-download-context";
import { loadAllImportDefinitionsAtom, createImportJobFromDefinitionAtom } from "@/atoms/import";
import { applyIdentifierCorrections, identifierErrorRows } from "@/lib/identifier-corrections";
import { useBaseData } from "@/atoms/base-data";
import { excelDataRowsFit } from "@/lib/excel-limits";
import { importJobDownloadSections, type ImportJobDownloadSection } from "@/lib/import-download-sections";
import { IMPORT_DOWNLOAD_FILENAME_SUFFIX, type ImportDownloadFilter } from "@/lib/import-download-query";
import { getBrowserRestClient } from "@/context/RestClientStore";
import { toast } from "@/hooks/use-toast";
import { useProgressDownload } from "@/hooks/use-progress-download";
import { getUploadPath } from "@/lib/import-mode-paths";
import {
  ANALYSE_AGAIN_LABEL,
  TOGGLE_COMMAND_PALETTE_EVENT,
  type TogglePaletteDetail,
} from "@/lib/import-job-analyse-again";
import type { Enums, Tables } from "@/lib/database.types";
import { groupTimeFrames } from "@/lib/time-frame";
import { TimeFrameGroupHeading } from "@/components/time-frame-group-heading";
import {
  ArrowDownToLine,
  BarChartHorizontal,
  Copy,
  Loader2,
  Download,
  Footprints,
  Home,
  LogOut,
  MapPinned,
  Network,
  Pilcrow,
  Plus,
  RefreshCw,
  RotateCcw,
  Search,
  Trash,
  Upload,
  User,
  Database,
  FileSpreadsheet,
  Binary,
  ChartColumn,
  Users,
  KeyRound,
  ListChecks,
  Play,
  Settings,
} from "lucide-react";

import {
  CommandDialog,
  CommandEmpty,
  CommandGroup,
  CommandInput,
  CommandItem,
  CommandList,
  CommandSeparator,
} from "@/components/ui/command";
import { DialogDescription, DialogTitle } from "@radix-ui/react-dialog";
import { VisuallyHidden } from "@radix-ui/react-visually-hidden";
import { ApiKeyDialog } from "./api-key-dialog";
import { paletteFilter } from "./palette-filter";

/** What a clone of an import job copies: its settings, or its settings and its upload (cpmwx2), or
 *  its settings and only the rows that failed on an identifier (public.import_job_identifier_error_rows). */
type CloneCopies = 'settings' | 'settings_and_upload' | 'identifier_error_rows';

const CLONE_LABELS: Record<CloneCopies, string> = {
  settings: 'Clone settings',
  settings_and_upload: 'Clone settings and upload',
  identifier_error_rows: 'Clone identifier error rows',
};

type ImportJobWithDefinition = Tables<'import_job'> & {
  import_definition: Tables<'import_definition'>;
};

/**
 * The review modes the palette offers, in order, each with the label that is also its palette value.
 * A review page opens with one of them highlighted, so Enter takes it: a new job's default
 * (public.import_job.review's column default), or the mode of the job being cloned.
 */
const REVIEW_MODES: readonly { mode: Enums<'import_review_mode'>; label: string; keywords?: string[] }[] = [
  { mode: 'if_warnings_or_errors', label: 'Review if warnings or errors' },
  { mode: 'if_errors', label: 'Review if errors' },
  { mode: 'always', label: 'Always review' },
  { mode: 'never', label: 'Never review', keywords: ['skip'] },
];
const DEFAULT_REVIEW_MODE: Enums<'import_review_mode'> = 'if_warnings_or_errors';
const reviewLabel = (mode: Enums<'import_review_mode'>) =>
  REVIEW_MODES.find((r) => r.mode === mode)?.label ?? REVIEW_MODES[0].label;

export function CommandPalette() {
  const [open, setOpen] = useState(false);
  const [pages, setPages] = useState<string[]>([]);
  const [search, setSearch] = useState('');
  const page = pages[pages.length - 1];

  // Create-job flow state
  const [allDefinitions, setAllDefinitions] = useState<Tables<'import_definition'>[]>([]);
  const [selectedDefinition, setSelectedDefinition] = useState<Tables<'import_definition'> | null>(null);
  const [selectedTimeFrameIdent, setSelectedTimeFrameIdent] = useState<string | null>(null);
  // The review mode chosen, held while the next page asks what an empty cell does (dbmsxy).
  const [selectedReview, setSelectedReview] = useState<Enums<'import_review_mode'>>(DEFAULT_REVIEW_MODE);
  // The highlighted item (cmdk's value), set when a page opens on a suggested choice: Enter takes it.
  const [highlighted, setHighlighted] = useState('');

  // Clone-job flow state: the source job and what the clone copies (cpmwx2). "settings" makes a job
  // that waits for a file (public.import_job_clone_settings); "settings_and_upload" also copies the
  // source's uploaded rows (public.import_job_clone_settings_and_upload).
  const [cloneSourceJob, setCloneSourceJob] = useState<ImportJobWithDefinition | null>(null);
  const [cloneCopies, setCloneCopies] = useState<CloneCopies>('settings');
  // A review page suggests a new job's default review mode, or the cloned job's own; any other page
  // starts on its first item (cmdk does that when the value is empty).
  const suggestedItem =
    page === 'create-job-review' ? reviewLabel(DEFAULT_REVIEW_MODE)
    : page === 'clone-job-review' && cloneSourceJob ? reviewLabel(cloneSourceJob.review)
    : '';
  useGuardedEffect(() => {
    setHighlighted(suggestedItem);
  }, [page, suggestedItem], 'CommandPalette:highlightSuggested');

  const router = useRouter();
  const { mutate } = useSWRConfig();
  const { logout } = useAuth();
  const setStateInspectorVisible = useSetAtom(debugInspectorVisibleAtom);
  const { canAccessAdminTools, canAccessGettingStarted, canImport } =
    usePermission();
  const importDownloadContext = useAtomValue(importDownloadContextAtom);
  const doLoadAllDefinitions = useSetAtom(loadAllImportDefinitionsAtom);
  const doCreateJob = useSetAtom(createImportJobFromDefinitionAtom);
  const { timeFrames } = useBaseData();
  // An import job may name any frame, so the palette lists them all (lib/time-frame.ts).
  const timeFrameGroups = groupTimeFrames(timeFrames, { forMenu: false });

  useGuardedEffect(
    () => {
    // An event may name the item to highlight (TogglePaletteDetail), so Enter takes it: for example
    // Analyse again, suggested once the system was fixed for the job shown (suggestAnalyseAgain).
    const openPalette = (e?: Event) => {
      const suggest = (e as CustomEvent<TogglePaletteDetail> | undefined)?.detail?.suggest;
      setOpen(true);
      if (suggest) setHighlighted(suggest);
    };

    const keydown = (e: KeyboardEvent) => {
      if (
        (e.key === "k" || e.key === "K") &&
        (e.metaKey || e.ctrlKey) &&
        e.shiftKey
      ) {
        e.preventDefault();
        openPalette();
      }
    };

    document.addEventListener("keydown", keydown);
    document.addEventListener(TOGGLE_COMMAND_PALETTE_EVENT, openPalette);

    return () => {
      document.removeEventListener("keydown", keydown);
      document.removeEventListener(TOGGLE_COMMAND_PALETTE_EVENT, openPalette);
    };
  }, [], 'CommandPalette:setupListeners');

  const resetPages = () => {
    setPages([]);
    setSearch('');
    setSelectedDefinition(null);
    setSelectedTimeFrameIdent(null);
    setCloneSourceJob(null);
    setAllDefinitions([]);
  };

  const handleOpenChange = (v: boolean) => {
    setOpen(v);
    if (!v) resetPages();
  };

  const handleResetAll = () => {
    setOpen(false);
    resetPages();
    const event = new CustomEvent("show-reset-dialog");
    document.dispatchEvent(event);
  };

  const handleRecalculateAll = () => {
    setOpen(false);
    resetPages();
    document.dispatchEvent(new CustomEvent(SHOW_RECALCULATE_ALL_DIALOG_EVENT));
  };

  const handleShowApiKey = () => {
    setOpen(false);
    resetPages();
    const event = new CustomEvent("show-api-key-dialog");
    document.dispatchEvent(event);
  };

  const navigate = (path: string) => {
    setOpen(false);
    resetPages();
    router.push(path);
  };

  const handleToggleStateInspector = () => {
    setStateInspectorVisible((prev) => !prev);
    setOpen(false);
    resetPages();
  };

  // --- Download flow ---
  const { startDownload } = useProgressDownload();
  const handleDownload = (filter: ImportDownloadFilter, format: 'csv' | 'xlsx') => {
    if (!importDownloadContext) return;
    setOpen(false);
    resetPages();
    const url = `/api/import/download?slug=${encodeURIComponent(importDownloadContext.jobSlug)}&filter=${encodeURIComponent(filter)}&format=${format}`;
    const filename = `${importDownloadContext.jobSlug}${IMPORT_DOWNLOAD_FILENAME_SUFFIX[filter]}.${format}`;
    startDownload(url, filename, {
      onError: (message) => toast({ title: "Download failed", description: message, variant: "destructive" }),
    });
    toast({ title: "Download started", description: `Downloading ${filename}...` });
  };
  // The job's downloads, as its Download menu lists them (importJobDownloadSections, 6xfw8b).
  const downloadSections = importDownloadContext ? importJobDownloadSections(importDownloadContext) : [];
  // Each kind of rows as two commands, CSV and Excel: on the Download page, and found by typing at the top.
  const downloadItems = (sections: ImportJobDownloadSection[]) =>
    sections.map((section) => {
      const label = `${section.label} (${section.rows.toLocaleString()})`;
      const excelFits = excelDataRowsFit(section.rows);
      return (
        <React.Fragment key={section.filter}>
          <CommandItem
            onSelect={() => handleDownload(section.filter, 'csv')}
            value={`Download ${section.label}: CSV`}
            keywords={["download", "export", "csv", section.filter.replace(/_/g, " ")]}
          >
            <FileSpreadsheet className="mr-2 h-4 w-4" />
            <span>{label}: CSV</span>
          </CommandItem>
          <CommandItem
            onSelect={() => excelFits && handleDownload(section.filter, 'xlsx')}
            disabled={!excelFits}
            value={`Download ${section.label}: Excel`}
            keywords={["download", "export", "excel", "xlsx", section.filter.replace(/_/g, " ")]}
          >
            <FileSpreadsheet className={`mr-2 h-4 w-4 ${excelFits ? "" : "text-gray-300"}`} />
            <span className={excelFits ? undefined : "text-gray-400"}>
              {label}: Excel{excelFits ? "" : " (too many rows, use CSV)"}
            </span>
          </CommandItem>
        </React.Fragment>
      );
    });

  // --- Identifier correction (6xfw8b) ---
  // A job of the identifier_correction definition, waiting for the filled-in mismatch file; the upload
  // page's Advanced offers Empty clears, which removes an identifier left empty. Made on a job with
  // identifier mismatches, it is made for that job (derived_from_job_id), so Apply corrections needs no pick.
  const handleCreateIdentifierCorrectionJob = async () => {
    const forJobId = importDownloadContext && importDownloadContext.identifierMismatchCount > 0
      ? importDownloadContext.jobId : null;
    setOpen(false);
    resetPages();
    try {
      const defs = await doLoadAllDefinitions();
      const def = defs.find((d) => d.slug === 'identifier_correction');
      if (!def) throw new Error("No identifier_correction definition");
      const job = await doCreateJob({
        definitionId: def.id,
        description: def.name,
        timeFrameIdent: null,
        defaultValidFrom: null,
        defaultValidTo: null,
        review: DEFAULT_REVIEW_MODE,
        emptyCells: null,
        derivedFromJobId: forJobId,
      });
      router.push(getUploadPath(def.mode, job.slug));
      toast({ title: `Created job ${job.id}` });
    } catch {
      toast({ title: "Failed to create the identifier correction job", variant: "destructive" });
    }
  };

  // Applies the finished correction job on this page to a job: a new job of that job's identifier
  // error rows with the right values written in (public.import_job_apply_identifier_corrections).
  const [applyTargets, setApplyTargets] = useState<Array<{ id: number; slug: string; description: string | null; identifier_mismatch_count: number | null }>>([]);
  const handleApplyCorrections = async (targetJobId: number) => {
    if (!importDownloadContext) return;
    setOpen(false);
    resetPages();
    try {
      const job = await applyIdentifierCorrections(targetJobId, importDownloadContext.jobId);
      router.push(`/import/jobs/${job.slug}/data`);
      toast({ title: `Applied corrections as job ${job.id}` });
    } catch (e) {
      toast({ title: "Failed to apply corrections", description: e instanceof Error ? e.message : undefined, variant: "destructive" });
    }
  };
  // Without a job it was made for, the person picks one of the jobs with identifier mismatches.
  const handleShowApplyTargets = async () => {
    setSearch('');
    try {
      const client = await getBrowserRestClient();
      const { data, error } = await client
        .from("import_job")
        .select("id, slug, description, identifier_mismatch_count")
        .eq("state", "finished")
        .gt("error_count", 0)
        .order("id", { ascending: false })
        .limit(50);
      if (error) throw error;
      const jobs = (data ?? []) as unknown as typeof applyTargets;
      setApplyTargets(jobs.filter((j) => (j.identifier_mismatch_count ?? 0) > 0));
      setPages((prev) => [...prev, 'apply-corrections-job']);
    } catch {
      toast({ title: "Failed to load jobs", variant: "destructive" });
    }
  };

  // --- Create-job flow ---
  const handleShowCreateJob = async () => {
    setSearch('');
    try {
      const defs = await doLoadAllDefinitions();
      setAllDefinitions(defs);
      setPages((prev) => [...prev, 'create-job-definition']);
    } catch {
      toast({ title: "Failed to load definitions", variant: "destructive" });
    }
  };

  const handleCreateJob = async (emptyCells: Enums<"import_empty_cells"> | null) => {
    if (!selectedDefinition) return;
    setOpen(false);
    resetPages();
    try {
      const job = await doCreateJob({
        definitionId: selectedDefinition.id,
        description: selectedDefinition.name,
        timeFrameIdent: selectedTimeFrameIdent,
        defaultValidFrom: null,
        defaultValidTo: null,
        review: selectedReview,
        emptyCells,
      });
      router.push(getUploadPath(selectedDefinition.mode, job.slug));
      toast({ title: `Created job ${job.id}` });
    } catch {
      toast({ title: "Failed to create job", variant: "destructive" });
    }
  };

  // --- Clone-job flow ---
  const handleCloneJob = async (copies: CloneCopies) => {
    if (!importDownloadContext) return;
    setSearch('');
    setCloneCopies(copies);
    try {
      const client = await getBrowserRestClient();
      const { data, error } = await client
        .from("import_job")
        .select("*, import_definition!inner(*)")
        .eq("slug", importDownloadContext.jobSlug)
        .single();
      if (error) throw error;
      setCloneSourceJob(data as ImportJobWithDefinition);
      setPages((prev) => [...prev, 'clone-job-review']);
    } catch {
      toast({ title: "Failed to load job details", variant: "destructive" });
    }
  };

  const handleClone = async (review: Enums<'import_review_mode'>) => {
    if (!cloneSourceJob) return;
    setOpen(false);
    resetPages();
    const def = cloneSourceJob.import_definition;
    // Cloning with the upload copies every uploaded row, a few seconds for a million rows: say so
    // until the new job's page opens.
    const progress = toast({
      title: `Cloning job ${cloneSourceJob.id}…`,
      description: (
        <span className="flex items-center gap-2">
          <Loader2 className="h-4 w-4 animate-spin" />
          {cloneCopies === 'settings' ? 'Copying its settings'
            : cloneCopies === 'settings_and_upload' ? 'Copying its settings and uploaded rows'
            : 'Copying its settings and the rows that failed on an identifier'}
        </span>
      ),
      duration: Infinity,
    });
    try {
      // The database holds the one list of settings a clone carries; the palette only picks which
      // clone and the new job's review mode.
      const client = await getBrowserRestClient();
      const args = { p_source_job_id: cloneSourceJob.id, p_review: review };
      const { data, error } = cloneCopies === 'settings'
        ? await client.rpc('import_job_clone_settings', args)
        : cloneCopies === 'settings_and_upload'
          ? await client.rpc('import_job_clone_settings_and_upload', args)
          : await client.rpc('import_job_clone_settings_and_upload', {
              ...args, p_row_ids: await identifierErrorRows(cloneSourceJob.id),
            });
      if (error || !data) throw error ?? new Error('No job returned');
      const job: Tables<'import_job'> = data;
      // A clone of the settings waits for a file; a clone with the upload runs, so open its data.
      router.push(cloneCopies === 'settings' ? getUploadPath(def.mode, job.slug) : `/import/jobs/${job.slug}/data`);
      progress.dismiss();
      toast({ title: `Cloned as job ${job.id}` });
    } catch {
      progress.dismiss();
      toast({ title: "Failed to clone job", variant: "destructive" });
    }
  };

  // --- Analyse-again flow (tvnn99) ---
  // The job's rows are analysed again in place (public.import_job_analyse_again, which decides
  // whether the job may be); the data page follows the job's progress as it does for any job.
  const handleAnalyseAgain = async () => {
    if (!importDownloadContext) return;
    const { jobId, jobSlug } = importDownloadContext;
    setOpen(false);
    resetPages();
    try {
      const client = await getBrowserRestClient();
      const { error } = await client.rpc('import_job_analyse_again', { job_id: jobId });
      if (error) throw error;
      await mutate(`import-job/${jobSlug}`);
      toast({ title: `Analysing job ${jobId} again` });
    } catch (e) {
      toast({
        title: "Failed to analyse the job again",
        description: e instanceof Error ? e.message : (e as { message?: string })?.message,
        variant: "destructive",
      });
    }
  };

  const placeholders: Record<string, string> = {
    'download-filter': 'Which rows, CSV or Excel?',
    'create-job-definition': 'Search definitions...',
    'create-job-time': 'Select time frame...',
    'create-job-review': 'Select review mode...',
    'create-job-empty-cells': 'What does an empty cell do?',
    'clone-job-review': 'Select review mode...',
    'apply-corrections-job': 'Which job had the identifier mismatches?',
  };

  /** Render a breadcrumb heading with clickable segments that navigate back.
   *  Each segment has a label. Non-last segments with `goToDepth` are clickable:
   *  goToDepth=0 goes to root (pages=[]), goToDepth=1 keeps first page, etc. */
  const crumbHeading = (...segments: Array<{ label: string; goToDepth?: number }>) => {
    const parts: Array<{ key: string; el: React.ReactNode }> = [];
    segments.forEach((seg, i) => {
      const isLast = i === segments.length - 1;
      if (i > 0) parts.push({ key: `sep-${i}`, el: <span className="text-zinc-400">{'\u203a'}</span> });
      if (isLast || seg.goToDepth == null) {
        parts.push({ key: `seg-${i}`, el: <span>{seg.label}</span> });
      } else {
        const depth = seg.goToDepth;
        parts.push({ key: `seg-${i}`, el: (
          <button className="hover:underline cursor-pointer" onClick={() => setPages(pages.slice(0, depth))}>
            {seg.label}
          </button>
        )});
      }
    });
    return <span className="flex items-center gap-1">{parts.map(p => <span key={p.key}>{p.el}</span>)}</span>;
  };

  return (
    <>
      <CommandDialog open={open} onOpenChange={handleOpenChange} filter={paletteFilter}
        value={highlighted} onValueChange={setHighlighted}>
        <VisuallyHidden>
          <DialogTitle>Command Palette</DialogTitle>
        </VisuallyHidden>
        <VisuallyHidden>
          <DialogDescription>
            Fast access to all functionality
          </DialogDescription>
        </VisuallyHidden>
        <CommandInput
          value={search}
          onValueChange={setSearch}
          placeholder={placeholders[page ?? ''] ?? "Type a command or search..."}
          onKeyDown={(e) => {
            if (e.key === 'Backspace' && !search && pages.length > 0) {
              e.preventDefault();
              setPages((prev) => prev.slice(0, -1));
            }
          }}
        />
        <CommandList>
          <CommandEmpty>No results found.</CommandEmpty>

          {/* ===== ROOT PAGE ===== */}
          {!page && (
            <>
              {importDownloadContext && canImport && (() => {
                const { totalRows, errorCount, identifierMismatchCount, identifierConflictCount, mode, state, derivedFromJobId, derivedFromJobSlug } = importDownloadContext;
                const finishedCorrectionJob = mode === 'identifier_correction' && state === 'finished';
                return (
                  <>
                    <CommandGroup heading={`Job ${importDownloadContext.jobId}`}>
                      <CommandItem
                        onSelect={() => { setPages([...pages, 'download-filter']); setSearch(''); }}
                        value={`Download job ${importDownloadContext.jobSlug}`}
                        keywords={["download", "export", "csv", "excel", "spreadsheet", "rows"]}
                      >
                        <Download className="mr-2 h-4 w-4" />
                        <span>Download job {importDownloadContext.jobSlug}…</span>
                        <span className="ml-auto text-xs text-muted-foreground">
                          {totalRows} rows{errorCount > 0 ? `, ${errorCount} errors` : ''}{identifierMismatchCount > 0 ? `, ${identifierMismatchCount} Identifier mismatch` : ''}{identifierConflictCount > 0 ? `, ${identifierConflictCount} Identifier conflict` : ''}
                        </span>
                      </CommandItem>
                      {importDownloadContext.canAnalyseAgain && (
                        <CommandItem
                          onSelect={handleAnalyseAgain}
                          value={ANALYSE_AGAIN_LABEL}
                          keywords={["analyse", "analyze", "again", "rerun", "re-analyse", "fixed"]}
                        >
                          <RotateCcw className="mr-2 h-4 w-4" />
                          <span>{ANALYSE_AGAIN_LABEL}</span>
                          <span className="ml-auto text-xs text-muted-foreground">all rows, replaces this analysis</span>
                        </CommandItem>
                      )}
                      {/* Typed at the top, a download is found without opening the Download page. */}
                      {search.trim() !== '' && downloadItems(downloadSections)}
                      <CommandItem
                        onSelect={() => handleCloneJob('settings')}
                        value="Clone settings…"
                        keywords={["clone", "copy", "new job", "re-upload"]}
                      >
                        <Copy className="mr-2 h-4 w-4" />
                        <span>Clone settings…</span>
                        <span className="ml-auto text-xs text-muted-foreground">a new job, upload a file</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() => handleCloneJob('settings_and_upload')}
                        value="Clone settings and upload…"
                        keywords={["clone", "copy", "run again", "same file"]}
                      >
                        <Copy className="mr-2 h-4 w-4" />
                        <span>Clone settings and upload…</span>
                        <span className="ml-auto text-xs text-muted-foreground">runs the same rows again</span>
                      </CommandItem>
                      {identifierMismatchCount + identifierConflictCount > 0 && (
                        <CommandItem
                          onSelect={() => handleCloneJob('identifier_error_rows')}
                          value="Clone identifier error rows…"
                          keywords={["clone", "copy", "identifier", "mismatch", "conflict", "run again"]}
                        >
                          <Copy className="mr-2 h-4 w-4" />
                          <span>Clone identifier error rows…</span>
                          <span className="ml-auto text-xs text-muted-foreground">runs the rows that failed on an identifier again</span>
                        </CommandItem>
                      )}
                      {finishedCorrectionJob && (derivedFromJobId ? (
                        <CommandItem
                          onSelect={() => handleApplyCorrections(derivedFromJobId)}
                          value={`Apply corrections to job ${derivedFromJobSlug ?? derivedFromJobId}`}
                          keywords={["apply", "identifier", "correction", "fix", "run again"]}
                        >
                          <Play className="mr-2 h-4 w-4" />
                          <span>Apply corrections to job {derivedFromJobSlug ?? derivedFromJobId}</span>
                          <span className="ml-auto text-xs text-muted-foreground">a new job of its identifier error rows</span>
                        </CommandItem>
                      ) : (
                        <CommandItem
                          onSelect={handleShowApplyTargets}
                          value="Apply corrections to a job…"
                          keywords={["apply", "identifier", "correction", "fix", "run again"]}
                        >
                          <Play className="mr-2 h-4 w-4" />
                          <span>Apply corrections to a job…</span>
                          <span className="ml-auto text-xs text-muted-foreground">a new job of its identifier error rows</span>
                        </CommandItem>
                      ))}
                    </CommandGroup>
                    <CommandSeparator />
                  </>
                );
              })()}
              {canImport && (
                <>
                  <CommandGroup heading="Import Actions">
                    <CommandItem
                      onSelect={handleCreateIdentifierCorrectionJob}
                      value="Create job to correct identifiers"
                      keywords={["identifier", "mismatch", "correction", "tax_ident", "stat_ident"]}
                    >
                      <Plus className="mr-2 h-4 w-4" />
                      <span>Create job to correct identifiers</span>
                      <span className="ml-auto text-xs text-muted-foreground">upload a job&apos;s identifier mismatch file</span>
                    </CommandItem>
                    <CommandItem
                      onSelect={handleShowCreateJob}
                      value="Create import job from definition"
                      keywords={["custom", "advanced"]}
                    >
                      <Plus className="mr-2 h-4 w-4" />
                      <span>Create import job from definition...</span>
                    </CommandItem>
                  </CommandGroup>
                  <CommandSeparator />
                </>
              )}
              <CommandGroup heading="Main Pages">
                <CommandItem onSelect={() => navigate("/")} value="Start page">
                  <Home className="mr-2 h-4 w-4" />
                  <span>Start page</span>
                </CommandItem>
                {canImport && (
                  <CommandItem onSelect={() => navigate("/import")} value="Import">
                    <Upload className="mr-2 h-4 w-4" />
                    <span>Import</span>
                  </CommandItem>
                )}
                <CommandItem
                  onSelect={() => navigate("/search")}
                  value="Find statistical units"
                >
                  <Search className="mr-2 h-4 w-4" />
                  <span>Find statistical units</span>
                </CommandItem>
                <CommandItem
                  onSelect={() => navigate("/reports")}
                  value="Reports"
                >
                  <BarChartHorizontal className="mr-2 h-4 w-4" />
                  <span>Reports</span>
                </CommandItem>
                <CommandItem
                  onSelect={() => navigate("/profile")}
                  value="Profile"
                >
                  <User className="mr-2 h-4 w-4" />
                  <span>Profile</span>
                </CommandItem>
                <CommandItem
                  onSelect={async () => {
                    setOpen(false);
                    resetPages();
                    await logout();
                  }}
                  value="Logout"
                >
                  <LogOut className="mr-2 h-4 w-4" />
                  <span>Logout</span>
                </CommandItem>
                <CommandItem
                  onSelect={handleShowApiKey}
                  value="Show API key"
                  keywords={["copy", "token"]}
                >
                  <KeyRound className="mr-2 h-4 w-4" />
                  <span>Show API key</span>
                </CommandItem>
              </CommandGroup>
              <CommandGroup heading="Other Pages">
                {/* Everyone may read the regions; the list has a Map button (z2qt08). */}
                <CommandItem
                  onSelect={() => navigate("/regions")}
                  value="Regions"
                  keywords={["region", "map", "geography", "hierarchy", "counties", "municipalities"]}
                >
                  <MapPinned className="mr-2 h-4 w-4" />
                  <span>Regions</span>
                </CommandItem>
                  {canAccessGettingStarted && (
                    <>
                      <CommandItem
                        onSelect={() => navigate("/getting-started")}
                        value="Getting started"
                      >
                        <Footprints className="mr-2 h-4 w-4" />
                        <span>Getting started</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() =>
                          navigate("/getting-started/activity-standard")
                        }
                        value="Select Activity Category Standard"
                      >
                        <Pilcrow className="mr-2 h-4 w-4" />
                        <span>Select Activity Category Standard</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() => navigate("/getting-started/upload-regions")}
                        value="Upload Regions"
                        keywords={["regions"]}
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Upload Regions</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() =>
                          navigate("/getting-started/upload-custom-sectors")
                        }
                        value="Upload Sectors"
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Upload Sectors</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() =>
                          navigate("/getting-started/upload-custom-legal-forms")
                        }
                        value="Upload Legal Forms"
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Upload Legal Forms</span>
                      </CommandItem>
                      <CommandItem
                        value="Upload Custom Activity Category Standards"
                        onSelect={() =>
                          navigate(
                            "/getting-started/upload-custom-activity-standard-codes"
                          )
                        }
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Upload Custom Activity Category Standards</span>
                      </CommandItem>
                    </>
                  )}
                  {canImport && (
                    <>
                      <CommandItem
                        onSelect={() => navigate("/import/legal-units")}
                        value="Upload Legal Units"
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Upload Legal Units</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() => navigate("/import/establishments")}
                        value="Upload Establishments"
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Upload Establishments</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() =>
                          navigate("/import/establishments-without-legal-unit")
                        }
                        value="Upload Establishments Without Legal Unit"
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Upload Establishments Without Legal Unit</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() => navigate("/import/legal-relationships")}
                        value="Upload Legal Relationships"
                        keywords={["power", "groups"]}
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Upload Legal Relationships</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() => navigate("/import/jobs")}
                        value="Import Jobs"
                      >
                        <FileSpreadsheet className="mr-2 h-4 w-4" />
                        <span>Import Jobs</span>
                      </CommandItem>
                    </>
                  )}
              </CommandGroup>
              <CommandSeparator />
              {canAccessAdminTools && (
                <>
                  <CommandGroup heading="Admin tools">
                    <CommandItem
                      onSelect={() => navigate("/admin")}
                      value="Admin Settings"
                      keywords={["users", "customize", "external", "ident", "variable", "size", "status", "source"]}
                    >
                      <Settings className="mr-2 h-4 w-4" />
                      <span>Admin & Customization</span>
                    </CommandItem>
                    <CommandItem
                      onSelect={() => navigate("/admin/upgrades")}
                      value="Software upgrades"
                      keywords={["update", "version"]}
                    >
                      <ArrowDownToLine className="mr-2 h-4 w-4" />
                      <span>Software upgrades</span>
                    </CommandItem>
                    <CommandItem
                      onSelect={() => navigate("/doc/er")}
                      value="Show ER Diagram"
                    >
                      <Network className="mr-2 h-4 w-4" />
                      <span>Show ER Diagram</span>
                    </CommandItem>
                    <CommandItem
                      onSelect={handleRecalculateAll}
                      value="Recalculate all statistical units and reports"
                      keywords={["refresh", "derive", "rebuild"]}
                    >
                      <RefreshCw className="mr-2 h-4 w-4" />
                      <span>Recalculate all statistical units and reports</span>
                    </CommandItem>
                    <CommandItem
                      onSelect={handleResetAll}
                      value="Reset"
                      keywords={["admin", "everything", "clean"]}
                    >
                      <Trash className="mr-2 h-4 w-4" />
                      <span>Reset..</span>
                    </CommandItem>
                    <CommandItem
                      onSelect={() => {
                        setOpen(false);
                        resetPages();
                        window.open("/pev2.html", "_blank");
                      }}
                      value="Postgres Explain Visualizer"
                      keywords={["pev2", "query", "performance"]}
                    >
                      <Database className="mr-2 h-4 w-4" />
                      <span>Postgres Explain Visualizer</span>
                    </CommandItem>
                    <CommandItem
                      onSelect={() => navigate("/admin/worker-tasks")}
                      value="Worker Tasks"
                      keywords={["queue", "inspector", "background", "jobs"]}
                    >
                      <ListChecks className="mr-2 h-4 w-4" />
                      <span>Worker Tasks</span>
                    </CommandItem>
                    <CommandItem
                      onSelect={handleToggleStateInspector}
                      value="Toggle Debug Inspector"
                      keywords={["developer", "tool"]}
                    >
                      <Binary className="mr-2 h-4 w-4" />
                      <span>Toggle Debug Inspector</span>
                    </CommandItem>
                  </CommandGroup>
                </>
              )}
            </>
          )}

          {/* ===== DOWNLOAD: EACH KIND OF ROWS, CSV OR EXCEL ===== */}
          {page === 'download-filter' && importDownloadContext && (
            <CommandGroup heading={crumbHeading(
              { label: `Job ${importDownloadContext.jobId}`, goToDepth: 0 },
              { label: `Download job ${importDownloadContext.jobSlug}` },
            )}>
              {downloadItems(downloadSections)}
            </CommandGroup>
          )}

          {/* ===== CREATE JOB: PICK DEFINITION ===== */}
          {page === 'create-job-definition' && (() => {
            const grouped = Object.groupBy(allDefinitions, (d) => d.mode);
            return Object.entries(grouped).map(([mode, defs]) => (
              <CommandGroup key={mode} heading={mode.replace(/_/g, ' ')}>
                {defs!.map((def) => (
                  <CommandItem key={def.id} onSelect={() => {
                    setSelectedDefinition(def);
                    if (def.valid_time_from === 'job_provided') {
                      setPages([...pages, 'create-job-time']); setSearch('');
                    } else {
                      setPages([...pages, 'create-job-review']); setSearch('');
                    }
                  }} value={`${def.name} ${def.slug} ${def.mode} ${def.custom ? 'custom' : 'system'}`}>
                    <span>{def.name}</span>
                    {def.custom && <span className="ml-2 text-xs text-muted-foreground">(custom)</span>}
                  </CommandItem>
                ))}
              </CommandGroup>
            ));
          })()}

          {/* ===== CREATE JOB: PICK TIME FRAME ===== */}
          {page === 'create-job-time' && (
            <CommandGroup heading={crumbHeading(
              { label: 'Create job', goToDepth: 0 },
              { label: selectedDefinition?.name ?? 'Definition', goToDepth: 1 },
              { label: 'Time frame' },
            )}>
              {timeFrameGroups.map((group) => (
                <CommandGroup key={group.group} heading={<TimeFrameGroupHeading group={group} />}>
                  {group.frames.map((tf) => (
                    <CommandItem key={tf.ident} onSelect={() => {
                      setSelectedTimeFrameIdent(tf.ident);
                      setPages([...pages, 'create-job-review']); setSearch('');
                    }} value={`${tf.name} ${tf.ident}`}>
                      {tf.name}
                    </CommandItem>
                  ))}
                </CommandGroup>
              ))}
            </CommandGroup>
          )}

          {/* ===== CREATE JOB: PICK REVIEW MODE ===== */}
          {page === 'create-job-review' && (
            <CommandGroup heading={crumbHeading(
              { label: 'Create job', goToDepth: 0 },
              { label: selectedDefinition?.name ?? 'Definition', goToDepth: 1 },
              { label: 'Review mode' },
            )}>
              {REVIEW_MODES.map((r) => (
                <CommandItem key={r.mode} value={r.label} keywords={r.keywords}
                  onSelect={() => { setSelectedReview(r.mode); setPages([...pages, 'create-job-empty-cells']); setSearch(''); }}>
                  {r.label}
                </CommandItem>
              ))}
            </CommandGroup>
          )}

          {/* ===== CREATE JOB: WHAT AN EMPTY CELL DOES (dbmsxy) ===== */}
          {page === 'create-job-empty-cells' && (
            <CommandGroup heading={crumbHeading(
              { label: 'Create job', goToDepth: 0 },
              { label: selectedDefinition?.name ?? 'Definition', goToDepth: 1 },
              { label: 'Empty cells' },
            )}>
              <CommandItem onSelect={() => handleCreateJob(null)} value="Empty cells as the definition says" keywords={["default", "definition"]}>
                <span>As the definition says</span>
                <span className="ml-auto text-xs text-muted-foreground">
                  {selectedDefinition?.empty_cells === 'upsert' ? 'Empty clears' : 'Empty keeps'}
                </span>
              </CommandItem>
              <CommandItem onSelect={() => handleCreateJob('patch')} value="Empty keeps the stored value" keywords={["keep", "patch"]}>
                Empty keeps: an empty cell keeps the stored value
              </CommandItem>
              <CommandItem onSelect={() => handleCreateJob('upsert')} value="Empty clears the stored value" keywords={["clear", "blank", "upsert"]}>
                Empty clears: an empty cell clears the stored value
              </CommandItem>
            </CommandGroup>
          )}

          {/* ===== CLONE JOB: PICK REVIEW MODE ===== */}
          {page === 'apply-corrections-job' && (
            <CommandGroup heading={crumbHeading({ label: 'Apply corrections to a job', goToDepth: 0 }, { label: 'Which job?' })}>
              {applyTargets.map((j) => (
                <CommandItem key={j.id} value={`job ${j.slug} ${j.description ?? ''}`} onSelect={() => handleApplyCorrections(j.id)}>
                  <span>Job {j.slug}</span>
                  <span className="ml-auto text-xs text-muted-foreground">
                    {j.identifier_mismatch_count} Identifier mismatch{j.description ? ` · ${j.description}` : ''}
                  </span>
                </CommandItem>
              ))}
            </CommandGroup>
          )}

          {page === 'clone-job-review' && cloneSourceJob && (
            <CommandGroup heading={crumbHeading(
              { label: CLONE_LABELS[cloneCopies], goToDepth: 0 },
              { label: cloneSourceJob.description ?? cloneSourceJob.import_definition.name },
            )}>
              {REVIEW_MODES.map((r) => (
                <CommandItem key={r.mode} value={r.label} keywords={r.keywords} onSelect={() => handleClone(r.mode)}>
                  {r.label}
                  {r.mode === cloneSourceJob.review && (
                    <span className="ml-auto text-xs text-muted-foreground">as job {cloneSourceJob.id}</span>
                  )}
                </CommandItem>
              ))}
            </CommandGroup>
          )}

        </CommandList>
      </CommandDialog>
      <ResetConfirmationDialog />
      <RecalculateAllConfirmationDialog />
      <ApiKeyDialog />
    </>
  );
}
