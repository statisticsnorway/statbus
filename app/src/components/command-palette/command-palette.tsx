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
import { useBaseData } from "@/atoms/base-data";
import { excelDataRowsFit } from "@/lib/excel-limits";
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

/** What a clone of an import job copies: its settings, or its settings and its upload (cpmwx2). */
type CloneCopies = 'settings' | 'settings_and_upload';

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

  // Download flow state
  const [downloadFilter, setDownloadFilter] = useState('');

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
    setDownloadFilter('');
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
  const handleDownload = (filter: string, format: string) => {
    if (!importDownloadContext) return;
    setOpen(false);
    resetPages();
    const url = `/api/import/download?slug=${encodeURIComponent(importDownloadContext.jobSlug)}&filter=${encodeURIComponent(filter)}&format=${format}`;
    const filename = `${importDownloadContext.jobSlug}-${filter}.${format}`;
    startDownload(url, filename, {
      onError: (message) => toast({ title: "Download failed", description: message, variant: "destructive" }),
    });
    toast({ title: "Download started", description: `Downloading ${filename}...` });
  };
  const getFilterRowCount = (filter: string) => {
    if (!importDownloadContext) return 0;
    const { totalRows, errorCount, warningCount } = importDownloadContext;
    if (filter === 'full') return totalRows;
    if (filter === 'ok') return totalRows - errorCount - warningCount;
    if (filter === 'warning') return warningCount;
    if (filter === 'error') return errorCount;
    return 0;
  };
  const getFilterLabel = (filter: string) => {
    const count = getFilterRowCount(filter);
    if (filter === 'full') return `All rows (${count.toLocaleString()})`;
    if (filter === 'ok') return `OK rows (${count.toLocaleString()})`;
    if (filter === 'warning') return `Warnings (${count.toLocaleString()})`;
    if (filter === 'error') return `Errors (${count.toLocaleString()})`;
    return filter;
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
          {cloneCopies === 'settings' ? 'Copying its settings' : 'Copying its settings and uploaded rows'}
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
        : await client.rpc('import_job_clone_settings_and_upload', args);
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
    'download-filter': 'Which rows to download?',
    'download-format': 'Choose format...',
    'create-job-definition': 'Search definitions...',
    'create-job-time': 'Select time frame...',
    'create-job-review': 'Select review mode...',
    'create-job-empty-cells': 'What does an empty cell do?',
    'clone-job-review': 'Select review mode...',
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
                const { totalRows, errorCount, warningCount } = importDownloadContext;
                const okCount = totalRows - errorCount - warningCount;
                return (
                  <>
                    <CommandGroup heading={`Job ${importDownloadContext.jobId}`}>
                      <CommandItem
                        onSelect={() => { setPages([...pages, 'download-filter']); setSearch(''); }}
                        value="Download rows"
                        keywords={["export", "csv", "excel", "spreadsheet"]}
                      >
                        <Download className="mr-2 h-4 w-4" />
                        <span>Download rows...</span>
                        <span className="ml-auto text-xs text-muted-foreground">
                          {totalRows} rows{errorCount > 0 ? `, ${errorCount} errors` : ''}{warningCount > 0 ? `, ${warningCount} warnings` : ''}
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
                    </CommandGroup>
                    <CommandSeparator />
                  </>
                );
              })()}
              {canImport && (
                <>
                  <CommandGroup heading="Import Actions">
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
                        onSelect={() => navigate("/import/unit-updates")}
                        value="Update Units"
                        keywords={["location", "coordinates", "contact", "statistics"]}
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Update Units</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() => navigate("/import/legal-units?strategy=update_only")}
                        value="Update legal units"
                        keywords={["update only", "existing"]}
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Update legal units</span>
                      </CommandItem>
                      <CommandItem
                        onSelect={() => navigate("/import/establishments?strategy=update_only")}
                        value="Update establishments"
                        keywords={["update only", "existing"]}
                      >
                        <Upload className="mr-2 h-4 w-4" />
                        <span>Update establishments</span>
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

          {/* ===== DOWNLOAD: PICK FILTER ===== */}
          {page === 'download-filter' && importDownloadContext && (() => {
            const { totalRows, errorCount, warningCount } = importDownloadContext;
            const okCount = totalRows - errorCount - warningCount;
            return (
              <CommandGroup heading={crumbHeading(
                { label: `Job ${importDownloadContext.jobId}`, goToDepth: 0 },
                { label: 'Download' },
              )}>
                <CommandItem onSelect={() => { setDownloadFilter('full'); setPages([...pages, 'download-format']); setSearch(''); }}
                  value="Download all rows" keywords={["full"]}>
                  Download all rows ({totalRows})
                </CommandItem>
                {okCount > 0 && (
                  <CommandItem onSelect={() => { setDownloadFilter('ok'); setPages([...pages, 'download-format']); setSearch(''); }}
                    value="Download OK rows" keywords={["good"]}>
                    <span className="text-green-700">Download OK rows ({okCount})</span>
                  </CommandItem>
                )}
                {warningCount > 0 && (
                  <CommandItem onSelect={() => { setDownloadFilter('warning'); setPages([...pages, 'download-format']); setSearch(''); }}
                    value="Download warnings" keywords={["invalid", "codes"]}>
                    <span className="text-amber-600">Download warnings ({warningCount})</span>
                  </CommandItem>
                )}
                {errorCount > 0 && (
                  <CommandItem onSelect={() => { setDownloadFilter('error'); setPages([...pages, 'download-format']); setSearch(''); }}
                    value="Download errors">
                    <span className="text-red-600">Download errors ({errorCount})</span>
                  </CommandItem>
                )}
              </CommandGroup>
            );
          })()}

          {/* ===== DOWNLOAD: PICK FORMAT ===== */}
          {page === 'download-format' && importDownloadContext && (() => {
            const filterRows = getFilterRowCount(downloadFilter);
            // filterRows counts data rows; the sheet also needs a header row.
            const excelDisabled = !excelDataRowsFit(filterRows);
            return (
              <CommandGroup heading={crumbHeading(
                { label: `Job ${importDownloadContext.jobId}`, goToDepth: 0 },
                { label: getFilterLabel(downloadFilter), goToDepth: 1 },
                { label: 'Format' },
              )}>
                <CommandItem onSelect={() => handleDownload(downloadFilter, 'csv')} value="csv">
                  <FileSpreadsheet className="mr-2 h-4 w-4" />
                  CSV
                </CommandItem>
                {excelDisabled ? (
                  <CommandItem disabled value="Excel (XLSX) disabled">
                    <FileSpreadsheet className="mr-2 h-4 w-4 text-gray-300" />
                    <span className="text-gray-400">
                      Excel — {filterRows.toLocaleString()} rows exceeds ~1M limit
                    </span>
                  </CommandItem>
                ) : (
                  <CommandItem onSelect={() => handleDownload(downloadFilter, 'xlsx')} value="Excel (XLSX)">
                    <FileSpreadsheet className="mr-2 h-4 w-4" />
                    Excel (XLSX)
                  </CommandItem>
                )}
              </CommandGroup>
            );
          })()}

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
          {page === 'clone-job-review' && cloneSourceJob && (
            <CommandGroup heading={crumbHeading(
              { label: cloneCopies === 'settings' ? 'Clone settings' : 'Clone settings and upload', goToDepth: 0 },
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
