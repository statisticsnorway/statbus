"use client";

import { useCallback, useRef, useState } from "react";
import { useAtomValue } from "jotai";
import useSWR, { useSWRConfig } from "swr";
import { logger } from "@/lib/client-logger";
import { describeError } from "@/lib/error-format";
import { pendingUpgradeStatusAtom } from "@/atoms/upgrade-status";
import { artifactSHAAtom, runningIdentityAtom } from "@/atoms/running-identity";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import {
  installedAsLabel,
  isParkedUpgrade,
  scheduledImageWaitSince,
  scheduleRefusalMessage,
  scheduleUpgrade,
  shouldRedirectAfterSchedule,
  upgradeScheduleAction,
  upgradeStateLabel,
} from "./upgrade-schedule";
import { compareUpgradeCandidates } from "./upgrade-ordering";
import { UpgradeNowConfirm } from "./upgrade-now-confirm";
import { currentAppRow, newerThanCurrentApp } from "./current-app";
import { upgradeLogFetchFailureText } from "./upgrade-log-message";
import { upgradeLogView, type UpgradeLogView } from "./upgrade-log-view";
import {
  HISTORY_PILLS,
  historyRowsForPill,
  partitionUpgradeRows,
  type HistoryPill,
} from "./upgrade-history";
import {
  runningVersionDisplay,
  type RunningIdentity,
} from "@/lib/running-identity";
import { statbusConfig } from "@/lib/statbus-config";
import {
  filterStaleInstallFailure,
  INSTALL_FAILURE_BANNER_WORDING,
  SystemInfoRow,
} from "./install-failure-banner";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/components/ui/collapsible";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import {
  ArrowDownToLine,
  Calendar,
  CheckCircle2,
  ChevronDown,
  Clock,
  Database,
  ExternalLink,
  Loader2,
  RotateCcw,
  SkipForward,
  XCircle,
} from "lucide-react";

type UpgradeState =
  | "available"
  | "scheduled"
  | "in_progress"
  | "completed"
  | "failed"
  | "rolled_back"
  | "dismissed"
  | "skipped"
  | "superseded";

export interface Upgrade {
  id: number;
  commit_sha: string;
  committed_at: string;
  commit_tags: string[];
  release_status: "commit" | "prerelease" | "release";
  display_name: string;
  display_state: string;
  /** Who scheduled it most recently (public.scheduled_by): an email, an operator or upgrade-service, or unknown; null if never scheduled. */
  scheduled_by: string | null;
  /** Who completed it (public.completed_by): an email, ./sb install, an operator or upgrade-service, or unknown; null if never completed. */
  completed_by: string | null;
  state: UpgradeState;
  summary: string;
  changes: string | null;
  has_migrations: boolean;
  from_commit_version: string | null;
  scheduled_at: string | null;
  started_at: string | null;
  completed_at: string | null;
  error: string | null;
  log_relative_file_path: string | null;
  rolled_back_at: string | null;
  docker_images_status: "building" | "ready" | "failed";
  release_builds_status: "building" | "ready" | "failed";
  skipped_at: string | null;
  dismissed_at: string | null;
  superseded_at: string | null;
  docker_images_downloaded: boolean;
  backup_path: string | null;
  recovery_attempts: number;
  recovery_parked_at: string | null;
  recovery_parked_reason: string | null;
}

interface SystemInfoSnapshot {
  rows: SystemInfoRow[];
  observedAt: number;
}

// STATBUS-308. A box whose upgrader is missing or stopped cannot follow
// its channel, and until now nothing said so: demo sat nine days with a stale
// page, looking healthy. This banner is the operator-facing half of that.
//
// TWO WAYS TO KNOW, and the second is why the first is not enough. An explicit
// bad state is reported by the service itself — but the headline case is the
// service being ABSENT, and a service that does not exist cannot report its own
// absence. So the writer refreshes system_info on every poll tick, and a row
// that has stopped being refreshed is the report that nothing is checking.
//
// THE YARDSTICK IS PRINTED BESIDE THE FACT so the operator judges severity
// themselves: "no self-check since 14:02 — expected every 6 hours" says both what
// was seen and what should have been. And the threshold is DERIVED from the
// interval the writer recorded, never a hardcoded number of minutes — if the
// poll cadence changes, this warning moves with it rather than silently
// measuring against a cadence that no longer exists.
const STALE_INTERVAL_MULTIPLE = 3;

function formatInterval(seconds: number): string {
  if (seconds % 3600 === 0) {
    const h = seconds / 3600;
    return h === 1 ? "every hour" : `every ${h} hours`;
  }
  const m = Math.round(seconds / 60);
  return m === 1 ? "every minute" : `every ${m} minutes`;
}

function UnitFloorWarning({
  systemInfo,
  observedAt,
}: {
  systemInfo?: SystemInfoRow[];
  observedAt?: number;
}) {
  if (!systemInfo) return null;

  const row = systemInfo.find((s) => s.key === "unit_floor_state");
  // No row at all: a box that has never run a version which writes it. Silent
  // rather than alarming — absence of the feature is not evidence of a fault.
  if (!row) return null;

  const detail =
    systemInfo.find((s) => s.key === "unit_floor_detail")?.value ?? "";
  const intervalSeconds = Number(
    systemInfo.find((s) => s.key === "unit_floor_poll_interval_seconds")
      ?.value ?? "0"
  );

  // not-applicable (non-Linux) and unknown-user are honest "cannot tell"
  // answers, not breaches. Alarming on them would train operators to ignore
  // this banner, which is the failure mode it exists to prevent.
  const healthyStates = ["ok", "not-applicable", "unknown-user"];
  const stateIsBad = !healthyStates.includes(row.value);

  const checkedAt = new Date(row.updated_at);
  const ageSeconds =
    observedAt === undefined ? 0 : (observedAt - checkedAt.getTime()) / 1000;
  const isStale =
    intervalSeconds > 0 &&
    ageSeconds > intervalSeconds * STALE_INTERVAL_MULTIPLE;

  if (!stateIsBad && !isStale) return null;

  const stateMessages: Record<string, string> = {
    "unit-file-missing":
      "The upgrader is not installed on this box. It will never take a new release on its own.",
    "unit-file-drifted":
      "The upgrader is running an outdated unit definition. Its timeouts and watchdog settings are whatever they were when it was installed.",
    inactive:
      "The upgrader is installed but not running, so no checks happen and this page will go stale.",
  };

  return (
    <div className="mb-6 rounded-md border border-amber-500/50 bg-amber-50 p-4 text-sm dark:bg-amber-950/30">
      <p className="font-semibold text-amber-900 dark:text-amber-200">
        This box may not be able to follow its upgrade channel
      </p>
      <ul className="mt-2 list-disc space-y-1 pl-5 text-amber-900 dark:text-amber-200">
        {stateIsBad && (
          <li>
            {stateMessages[row.value] ??
              `The upgrader reports state "${row.value}".`}
            {detail && (
              <span className="block text-xs opacity-80">{detail}</span>
            )}
          </li>
        )}
        {isStale && (
          <li>
            No self-check since {checkedAt.toLocaleString()} — expected{" "}
            {formatInterval(intervalSeconds)}. Nothing is currently reporting on
            this box&apos;s upgrader.
          </li>
        )}
      </ul>
      <p className="mt-3 text-amber-900 dark:text-amber-200">
        To repair, run the install entrypoint on the server. It is idempotent
        and safe to re-run:{" "}
        <code className="font-mono">cd ~/statbus &amp;&amp; ./sb install</code>
      </p>
    </div>
  );
}

function StateBadge({ state, label }: { state: UpgradeState; label: string }) {
  // Label comes from PostgREST's public.display_state(upgrade) so the UI
  // doesn't duplicate the enum → human-readable mapping. The className
  // per state stays in the UI since it's styling, not presentation.
  const classes: Record<UpgradeState, string> = {
    available: "bg-blue-100 text-blue-800",
    scheduled: "bg-yellow-100 text-yellow-800",
    in_progress: "bg-purple-100 text-purple-800",
    completed: "bg-green-100 text-green-800",
    failed: "bg-red-100 text-red-800",
    rolled_back: "bg-orange-100 text-orange-800",
    dismissed: "bg-gray-100 text-gray-700",
    skipped: "bg-gray-100 text-gray-600",
    superseded: "bg-gray-100 text-gray-500",
  };
  return <Badge className={classes[state]}>{label}</Badge>;
}

const fetcher = async (url: string) => {
  const resp = await fetch(url, {
    headers: { Accept: "application/json" },
    credentials: "include",
  });
  if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
  return resp.json();
};

const systemInfoFetcher = async (url: string): Promise<SystemInfoSnapshot> => {
  const [rows, latestCompleted] = await Promise.all([
    fetcher(url) as Promise<SystemInfoRow[]>,
    fetcher(
      "/rest/upgrade?select=completed_at&state=eq.completed&completed_at=not.is.null&order=completed_at.desc&limit=1"
    ) as Promise<Array<{ completed_at: string }>>,
  ]);

  return {
    // A successful upgrade is the durable fact. Best-effort cleanup of these
    // legacy keys may fail, but no consumer of this snapshot should then show
    // an install failure which predates that success.
    rows: filterStaleInstallFailure(
      rows,
      latestCompleted[0]?.completed_at ?? null
    ),
    observedAt: Date.now(),
  };
};

async function patchUpgrade(
  id: number,
  body: Record<string, unknown>
): Promise<void> {
  const resp = await fetch(`/rest/upgrade?id=eq.${id}`, {
    method: "PATCH",
    headers: {
      "Content-Type": "application/json",
      Prefer: "return=minimal",
    },
    credentials: "include",
    body: JSON.stringify(body),
  });
  if (!resp.ok) {
    const text = await resp.text();
    throw new Error(`PATCH failed: ${text}`);
  }
}

export default function UpgradesPage() {
  const artifactSHA = useAtomValue(artifactSHAAtom);
  const runningIdentity = useAtomValue(runningIdentityAtom);
  const { data: currentRows } = useSWR<Upgrade[]>(
    artifactSHA
      ? `/rest/upgrade?select=*,display_name,display_state,scheduled_by,completed_by&commit_sha=eq.${artifactSHA}`
      : null,
    fetcher,
    { refreshInterval: 30000, revalidateOnFocus: true }
  );
  const currentUpgrade = currentAppRow(artifactSHA, currentRows);
  const [hasActiveUpgradeForPolling, setHasActiveUpgradeForPolling] =
    useState(false);
  const {
    data: upgrades,
    error,
    mutate,
  } = useSWR<Upgrade[]>(
    // display_name, display_state and scheduled_by are PostgREST computed
    // columns (functions taking the row type) — must be listed explicitly in
    // select; select=* only covers real + GENERATED columns.
    "/rest/upgrade?select=*,display_name,display_state,scheduled_by,completed_by&order=committed_at.desc&limit=100",
    fetcher,
    {
      // Poll fast (3s) when an upgrade is active, slow (30s) otherwise.
      refreshInterval: hasActiveUpgradeForPolling ? 3000 : 30000,
      revalidateOnFocus: true,
      onSuccess: (data) => {
        setHasActiveUpgradeForPolling(
          data?.some(
            (u) =>
              u.started_at &&
              !u.completed_at &&
              !u.error &&
              !u.rolled_back_at &&
              !isParkedUpgrade(u)
          ) ?? false
        );
      },
    }
  );
  const { data: systemInfoSnapshot } = useSWR<SystemInfoSnapshot>(
    "/rest/system_info",
    systemInfoFetcher,
    { refreshInterval: 30000 }
  );
  const systemInfo = systemInfoSnapshot?.rows;
  const [acting, setActing] = useState<number | null>(null);
  const [checking, setChecking] = useState(false);
  // Used by the Schedule-check effect to detect "discovery completed
  // after our click" — captured at click time, compared against the
  // post-SSE-refresh lastDiscoverAt to identify the round-trip's end.
  const [checkInitialDiscoverAt, setCheckInitialDiscoverAt] = useState<
    string | null
  >(null);
  // Safety-net timeout fires only when the daemon is truly wedged
  // (5min — accommodates slow GitHub API + GHCR responses). Cleared
  // by the completion-detection effect on the happy path.
  const checkSafetyTimeoutRef = useRef<ReturnType<typeof setTimeout> | null>(
    null
  );
  // Global SWR mutate — used by the SSE-refresh effect to invalidate
  // both `/rest/upgrade` AND `/rest/system_info` (the latter has no
  // local mutate exposed; we need it because `upgrade_last_discover_at`
  // lives in system_info and is the operator-visible "did the daemon
  // actually run?" signal that the completion-detection effect watches).
  const { mutate: mutateGlobal } = useSWRConfig();

  // Refresh the upgrade list AND system_info when SSE delivers an
  // `upgrade_changed` event (forwarded by SSEConnectionManager via
  // pendingUpgradeStatusAtom). Including system_info in the same
  // refresh batch is what makes the Schedule-check completion-
  // detection effect (next) work — it needs a fresh lastDiscoverAt
  // value to compare against the click-time snapshot.
  const upgradeStatus = useAtomValue(pendingUpgradeStatusAtom);
  useGuardedEffect(
    () => {
      mutate();
      mutateGlobal("/rest/system_info");
    },
    [upgradeStatus, mutate, mutateGlobal],
    "UpgradesPage:sse-refresh"
  );

  const channel =
    systemInfo?.find((s) => s.key === "upgrade_channel")?.value ?? "stable";
  const lastDiscoverAt = systemInfo?.find(
    (s) => s.key === "upgrade_last_discover_at"
  )?.value;
  // Why the last check could not finish, e.g. "cannot reach github.com: ...".
  // The upgrade service writes it with upgrade_last_discover_at and removes it
  // when a check succeeds, so its presence is the current answer.
  const lastDiscoverError = systemInfo?.find(
    (s) => s.key === "upgrade_last_discover_error"
  )?.value;

  // Schedule-check completion-detection effect (SSE-driven). When
  // `lastDiscoverAt` updates past the value captured at click time, the
  // daemon has completed its discovery tick — clear `checking` + the
  // safety timeout. The SSE pipeline already drives the systemInfo
  // refresh via the sse-refresh effect above (which now also mutates
  // /rest/system_info). No polling, no manual fetches.
  useGuardedEffect(
    () => {
      if (!checking || checkInitialDiscoverAt === null || !lastDiscoverAt) {
        return;
      }
      if (lastDiscoverAt !== checkInitialDiscoverAt) {
        setChecking(false);
        setCheckInitialDiscoverAt(null);
        if (checkSafetyTimeoutRef.current) {
          clearTimeout(checkSafetyTimeoutRef.current);
          checkSafetyTimeoutRef.current = null;
        }
      }
    },
    [checking, checkInitialDiscoverAt, lastDiscoverAt],
    "UpgradesPage:check-completion"
  );
  const diskFreeGB = systemInfo?.find((s) => s.key === "disk_free_gb")?.value;
  const diskFree = diskFreeGB ? parseInt(diskFreeGB, 10) : null;

  // Fresh-install-failure banner. Populated by install.sh via
  // `./sb support write-admin-ui-row` when ./sb install exits non-zero;
  // cleared by the next successful install (stampInstallInvocationTracking).
  const installLastError = systemInfo?.find(
    (s) => s.key === "install_last_error"
  )?.value;
  const installLastErrorAt = systemInfo?.find(
    (s) => s.key === "install_last_error_at"
  )?.value;
  const installLastBundlePath = systemInfo?.find(
    (s) => s.key === "install_last_bundle_path"
  )?.value;
  // Last successful install-invocation tracking. Written by install.go's
  // post-completion defer via stampInstallInvocationTracking.
  const installLastAt = systemInfo?.find(
    (s) => s.key === "install_last_at"
  )?.value;
  const installLastLogRelativeFilePath = systemInfo?.find(
    (s) => s.key === "install_last_log_relative_file_path"
  )?.value;

  const [actionError, setActionError] = useState<string | null>(null);
  const [historyPill, setHistoryPill] = useState<HistoryPill>("completed");

  // Detect when an upgrade takes the app down — show the maintenance page inline.
  const hasActiveUpgrade = upgrades?.some(
    (u) =>
      u.state === "scheduled" ||
      (u.state === "in_progress" && !isParkedUpgrade(u))
  );
  const showMaintenanceView = error && hasActiveUpgrade;
  const activeUpgradeRow = upgrades?.find(
    (u) =>
      u.state === "scheduled" ||
      (u.state === "in_progress" && !isParkedUpgrade(u))
  );
  const maintenanceErrorMessage = error?.message;
  const activeUpgradeCommitSHA = activeUpgradeRow?.commit_sha;
  const activeUpgradeState = activeUpgradeRow?.state;

  const act = useCallback(
    async (id: number, body: Record<string, unknown>) => {
      setActing(id);
      setActionError(null);
      try {
        await patchUpgrade(id, body);
        await mutate();
      } catch (err) {
        setActionError(describeError(err));
      } finally {
        setActing(null);
      }
    },
    [mutate]
  );

  const scheduleNow = useCallback(
    async (upgrade: Upgrade) => {
      setActing(upgrade.id);
      setActionError(null);
      try {
        const result = await scheduleUpgrade(upgrade.commit_sha);
        if (shouldRedirectAfterSchedule(result.schedule_result)) {
          await mutate();
          window.location.assign(
            `/maintenance.html?return=${encodeURIComponent(window.location.pathname)}`
          );
          return;
        }
        setActionError(scheduleRefusalMessage(result.schedule_result));
      } catch (err) {
        setActionError(describeError(err));
      } finally {
        setActing(null);
      }
    },
    [mutate]
  );

  // When the API goes down during an active upgrade, redirect to the
  // maintenance page with a return URL. The maintenance page shows live
  // progress and redirects back when the app is healthy again.
  useGuardedEffect(
    () => {
      if (!showMaintenanceView) return;

      const returnPath = encodeURIComponent(window.location.pathname);
      logger.info("UpgradesPage", "Redirecting to maintenance.html", {
        reason: maintenanceErrorMessage
          ? `fetch failed: ${maintenanceErrorMessage}`
          : "active upgrade detected",
        activeUpgrade: activeUpgradeCommitSHA
          ? {
              commit_sha: activeUpgradeCommitSHA,
              state: activeUpgradeState,
            }
          : null,
      });
      window.location.assign(`/maintenance.html?return=${returnPath}`);
    },
    [
      showMaintenanceView,
      maintenanceErrorMessage,
      activeUpgradeCommitSHA,
      activeUpgradeState,
    ],
    "UpgradesPage:maintenance-redirect"
  );

  return (
    <main className="mx-auto flex w-full max-w-5xl flex-col py-8 md:py-12">
      <h1 className="text-center mb-3 text-xl lg:text-2xl">
        Software Upgrades
      </h1>
      <p className="mb-8 text-center text-muted-foreground">
        Manage StatBus software updates
      </p>

      {/* STATBUS-308: an operator reading a stale page should be TOLD why it is
          stale, before they read anything else on it. */}
      <UnitFloorWarning
        systemInfo={systemInfo}
        observedAt={systemInfoSnapshot?.observedAt}
      />

      {/* Status header */}
      <div className="mb-8 flex flex-wrap items-center justify-center gap-4 text-sm text-muted-foreground">
        <span>
          Channel: <strong className="text-foreground">{channel}</strong>
        </span>
        {lastDiscoverAt && (
          <span>
            Last checked:{" "}
            <strong className="text-foreground">
              {new Date(lastDiscoverAt).toLocaleString()}
            </strong>
          </span>
        )}
        {lastDiscoverError && (
          <Badge
            className="bg-red-100 text-red-800"
            data-testid="discover-error"
          >
            Check failed: {lastDiscoverError}
          </Badge>
        )}
        {diskFree !== null && diskFree > 10 && (
          <span>
            Disk: <strong className="text-foreground">{diskFree}G free</strong>
          </span>
        )}
        {diskFree !== null && diskFree <= 10 && diskFree > 5 && (
          <Badge className="bg-yellow-100 text-yellow-800">
            Low disk: {diskFree}G free
          </Badge>
        )}
        {diskFree !== null && diskFree <= 5 && (
          <Badge className="bg-red-100 text-red-800">
            Disk critical: {diskFree}G free — contact IT
          </Badge>
        )}
        <Button
          size="sm"
          variant="outline"
          disabled={checking}
          onClick={async () => {
            // `upgrade_request_check` is fire-and-forget — it just emits
            // `NOTIFY upgrade_check` for the Go upgrader to pick up
            // (see doc/db/function/public_upgrade_request_check().md). The
            // actual GitHub release-feed scan + image-readiness probe runs
            // in the daemon and can take 5-30s (and legitimately longer
            // on GitHub API rate limits or slow GHCR manifest fetches).
            //
            // Completion is delivered via the existing SSE pipeline —
            // the daemon's UPDATE on public.upgrade rows fires the
            // `upgrade_changed` channel, which SSEConnectionManager
            // forwards into pendingUpgradeStatusAtom, which the
            // sse-refresh effect above translates into both `mutate()`
            // on /rest/upgrade AND `mutateGlobal('/rest/system_info')`.
            // The check-completion effect (defined near lastDiscoverAt)
            // then detects the new `upgrade_last_discover_at` and
            // clears `checking`.
            //
            // This onClick is correspondingly simple: snapshot
            // lastDiscoverAt, POST, arm a 5min safety timeout for the
            // truly-stuck case, and let the SSE pipeline do the rest.
            setActionError(null);
            setCheckInitialDiscoverAt(lastDiscoverAt ?? null);
            setChecking(true);

            // 5 min safety net — daemon legitimately takes 5-30s but
            // can stretch on GitHub API rate-limit responses. Cleared
            // by the check-completion effect on the happy path.
            if (checkSafetyTimeoutRef.current) {
              clearTimeout(checkSafetyTimeoutRef.current);
            }
            checkSafetyTimeoutRef.current = setTimeout(() => {
              setChecking(false);
              setCheckInitialDiscoverAt(null);
              checkSafetyTimeoutRef.current = null;
              setActionError(
                "Discovery did not complete within 5 minutes. " +
                  "The upgrader may be stuck or unreachable — " +
                  "check the host with: `./sb upgrade check`."
              );
            }, 5 * 60_000);

            try {
              const resp = await fetch("/rest/rpc/upgrade_request_check", {
                method: "POST",
                credentials: "include",
              });
              if (!resp.ok) {
                throw new Error(
                  `POST upgrade_request_check failed: ${resp.status} ${resp.statusText}`
                );
              }
              // Happy-path: SSE delivers `upgrade_changed`, the
              // check-completion effect clears `checking` + the
              // safety timeout.
            } catch (e) {
              // POST itself failed (network, auth, RPC missing). Bail
              // immediately — don't wait for SSE that will never come.
              if (checkSafetyTimeoutRef.current) {
                clearTimeout(checkSafetyTimeoutRef.current);
                checkSafetyTimeoutRef.current = null;
              }
              setChecking(false);
              setCheckInitialDiscoverAt(null);
              setActionError(`Schedule check failed: ${describeError(e)}`);
            }
          }}
        >
          {checking ? (
            <Loader2 className="mr-1.5 h-3.5 w-3.5 animate-spin" />
          ) : (
            <RotateCcw className="mr-1.5 h-3.5 w-3.5" />
          )}
          {checking ? "Checking..." : "Schedule check"}
        </Button>
      </div>

      {/*
        Prominent inline status for the Schedule-check action. The button
        itself flips to "Checking..." but that's small and easy to miss
        among per-upgrade-row "Release artifacts building..." messages.
        This banner makes the global check action's progress visible
        while we wait for niue → GitHub API → image registry round-trips
        (typically 5-30s; can stretch on slow/rate-limited responses).
      */}
      {checking && (
        <Card className="mb-4 border-blue-300 bg-blue-50">
          <CardContent className="flex items-center gap-3 pt-6">
            <Loader2 className="h-5 w-5 animate-spin text-blue-700" />
            <div className="text-sm text-blue-900">
              <p className="font-medium">
                Checking GitHub for new releases and image readiness...
              </p>
              <p className="text-xs text-blue-800">
                This can take 10-30 seconds. The upgrader is contacting the
                GitHub release feed and probing the GHCR image manifests. The
                page will update automatically when the check completes.
              </p>
            </div>
          </CardContent>
        </Card>
      )}

      {installLastError && (
        <Card className="mb-4 border-red-300 bg-red-50">
          <CardContent className="space-y-2 pt-6">
            <p className="font-semibold text-red-900">
              Last install attempt failed
            </p>
            <p className="font-mono text-sm text-red-900">{installLastError}</p>
            {installLastErrorAt && (
              <p className="text-xs text-red-800">
                Recorded {new Date(installLastErrorAt).toLocaleString()}
              </p>
            )}
            {installLastBundlePath && (
              <p className="text-xs text-red-800">
                Support bundle on disk:{" "}
                <span className="font-mono">{installLastBundlePath}</span>
              </p>
            )}
            <p className="text-xs text-red-800">
              {INSTALL_FAILURE_BANNER_WORDING}
            </p>
          </CardContent>
        </Card>
      )}

      {/* STATBUS-455: the one card that answers "what is serving right now",
          keyed on the exact-SHA match of the responding artifact — never on
          "newest completed", which lies after a rollback. The install
          invocation and full SHA live inside the card's disclosures. */}
      <RunningCard
        artifactSHA={artifactSHA}
        runningIdentity={runningIdentity}
        currentRows={currentRows}
        installLastAt={installLastError ? undefined : installLastAt}
        installLastLogRelativeFilePath={installLastLogRelativeFilePath}
      />

      {error && (
        <Card className="mb-4 border-red-200 bg-red-50">
          <CardContent className="pt-6">
            <p className="text-red-800">
              Failed to load upgrades: {error.message}
            </p>
          </CardContent>
        </Card>
      )}

      {actionError && (
        <Card className="mb-4 border-red-200 bg-red-50">
          <CardContent className="pt-6">
            <p className="text-red-800">Action failed: {actionError}</p>
          </CardContent>
        </Card>
      )}

      {!upgrades && !error && (
        <div className="flex justify-center py-12">
          <Loader2 className="h-8 w-8 animate-spin text-muted-foreground" />
        </div>
      )}

      {upgrades && upgrades.length === 0 && (
        <Card>
          <CardContent className="pt-6 text-center text-muted-foreground">
            No upgrades discovered yet. The upgrader will check periodically.
          </CardContent>
        </Card>
      )}

      {upgrades &&
        upgrades.length > 0 &&
        (() => {
          // Categorize upgrades. The row matching the responding artifact is
          // excluded from every bucket — it appears once, in the Running card.
          const {
            history,
            available: discovered,
            actionable,
          } = partitionUpgradeRows(upgrades, currentUpgrade?.id ?? null);
          let available = discovered;

          // Drop available rows that aren't newer than what's running. Without
          // this filter, an older prerelease (say rc.64) outranks newer edge
          // commits via the tier-first sort below, surfacing a downgrade as
          // "Recommended". Mirrors the backend's supersede semantics in
          // migrations/20260418204304_supersede_respects_release_status_hierarchy.up.sql.
          if (currentUpgrade) {
            available = available.filter((u) =>
              newerThanCurrentApp(u, currentUpgrade)
            );
          }

          // Sort available by release tier, then by calendar version within the
          // tier. Discovery iterates newest tags first, so insertion ids run in
          // the opposite direction when several tags arrive in one pass.
          // committed_at is only a tie-break for aliases/equivalent versions.
          available.sort(compareUpgradeCandidates);

          // When an upgrade is scheduled or in-progress, hide available entries entirely.
          // The user only needs to see the active upgrade, not other options.
          const hasActiveAction = actionable.some((u) => {
            const s = u.state;
            return (
              s === "scheduled" || (s === "in_progress" && !isParkedUpgrade(u))
            );
          });

          // Only show the latest available prominently. Older ones go behind a collapsible.
          const latestAvailable =
            !hasActiveAction && available.length > 0 ? available[0] : null;
          const olderAvailable = !hasActiveAction ? available.slice(1) : [];

          // Migrations badge propagation: if ANY available release has migrations,
          // the latest must show it (upgrading to latest runs all intermediate migrations).
          const anyAvailableHasMigrations = available.some(
            (u) => u.has_migrations
          );
          const latestWithMigrations =
            latestAvailable && anyAvailableHasMigrations
              ? { ...latestAvailable, has_migrations: true }
              : latestAvailable;

          // History records attempts, independently of the responding artifact.
          const historyRest = history;

          const filteredHistory = historyRowsForPill(historyRest, historyPill);

          const renderCard = (
            u: Upgrade,
            variant?: "recommended" | "superseded"
          ) => {
            const status = u.state;
            const canRestore = newerThanCurrentApp(u, currentUpgrade);
            return (
              <UpgradeCard
                key={u.id}
                upgrade={u}
                status={status}
                variant={variant}
                acting={acting === u.id}
                canRestore={canRestore}
                onScheduleNow={() => scheduleNow(u)}
                onUnschedule={() =>
                  act(u.id, { state: "available", scheduled_at: null })
                }
                onRefetch={() => {}}
                onSkip={() =>
                  // Skip is for available upgrades. State transitions
                  // available → skipped.
                  act(u.id, {
                    state: "skipped",
                    skipped_at: new Date().toISOString(),
                  })
                }
                onDismiss={() =>
                  // Dismiss is for failed / rolled_back. State transitions
                  // failed|rolled_back → dismissed. The underlying error /
                  // rollback evidence stays on the row.
                  act(u.id, {
                    state: "dismissed",
                    dismissed_at: new Date().toISOString(),
                  })
                }
                onRestore={() =>
                  // Restore applies to user-skipped rows. Goes back to
                  // available; the CHECK requires other lifecycle columns
                  // to be NULL, so clearing skipped_at is enough.
                  act(u.id, { state: "available", skipped_at: null })
                }
              />
            );
          };

          // Merge actionable items + recommended upgrade into one list, sorted
          // by topology (newest first). The recommended upgrade IS the fix for
          // a failed upgrade — it belongs in the same visual priority as errors,
          // not in a separate section below them.
          const topSection: {
            u: Upgrade;
            variant?: "recommended" | "superseded";
          }[] = [
            ...actionable.map((u) => ({ u })),
            ...(latestWithMigrations
              ? [
                  {
                    u: latestWithMigrations,
                    variant: currentUpgrade
                      ? ("recommended" as const)
                      : undefined,
                  },
                ]
              : []),
          ].sort((a, b) => b.u.id - a.u.id);

          return (
            <div className="space-y-3">
              {/* Actionable + recommended, sorted by topology (newest first) */}
              {topSection.map(({ u, variant }) => renderCard(u, variant))}

              {/* Older available releases behind collapsible — labelled "superseded"
                with "Install anyway" on the button. This is intentional:
                it tells the operator a newer version exists (the recommended one above)
                but still lets them install this specific version if they need it. */}
              {olderAvailable.length > 0 && (
                <Collapsible>
                  <CollapsibleTrigger className="flex w-full items-center gap-2 rounded-md border border-dashed border-muted-foreground/25 px-4 py-2 text-sm text-muted-foreground hover:bg-muted/50 transition-colors">
                    <ChevronDown className="h-4 w-4" />
                    {olderAvailable.length} superseded upgrade
                    {olderAvailable.length !== 1 ? "s" : ""}
                  </CollapsibleTrigger>
                  <CollapsibleContent className="space-y-3 mt-3">
                    {olderAvailable.map((u) => renderCard(u, "superseded"))}
                  </CollapsibleContent>
                </Collapsible>
              )}

              {/* Past attempts (completions, superseded, skipped/dismissed),
                  filtered by pill. The running row is not here — it is in the
                  Running card above. */}
              {historyRest.length > 0 && (
                <Collapsible>
                  <CollapsibleTrigger className="flex w-full items-center gap-2 rounded-md border border-dashed border-muted-foreground/25 px-4 py-2 text-sm text-muted-foreground hover:bg-muted/50 transition-colors">
                    <ChevronDown className="h-4 w-4" />
                    History
                    <div
                      className="ml-auto flex items-center gap-1"
                      onClick={(e) => e.stopPropagation()}
                    >
                      {HISTORY_PILLS.map((pill) => (
                        <span
                          key={pill.id}
                          onClick={() => setHistoryPill(pill.id)}
                          className={`cursor-pointer rounded px-1.5 py-0.5 text-xs transition-opacity ${
                            historyPill === pill.id
                              ? "bg-green-100 text-green-800"
                              : "bg-gray-100 text-gray-400 opacity-40"
                          }`}
                        >
                          {pill.label}
                        </span>
                      ))}
                    </div>
                  </CollapsibleTrigger>
                  <CollapsibleContent className="space-y-3 mt-3">
                    {filteredHistory.length > 0 ? (
                      filteredHistory.map((u) => renderCard(u))
                    ) : (
                      <p className="px-1 text-xs italic text-muted-foreground">
                        {historyPill === "all"
                          ? "No past upgrades."
                          : `No ${historyPill} upgrades.`}
                      </p>
                    )}
                  </CollapsibleContent>
                </Collapsible>
              )}
            </div>
          );
        })()}
    </main>
  );
}

/** The one card that answers "what is serving right now, and did its install
 *  work" (STATBUS-455). Keyed on the exact-SHA match of the responding
 *  artifact against the ledger — never on "newest completed", which lies
 *  after a rollback. A matched but non-completed row keeps its real state
 *  badge; only a completed row (or a proven artifact with no ledger row at
 *  all) earns the "Running" label. */
function RunningCard({
  artifactSHA,
  runningIdentity,
  currentRows,
  installLastAt,
  installLastLogRelativeFilePath,
}: {
  artifactSHA: string | null;
  runningIdentity: RunningIdentity | null;
  currentRows: Upgrade[] | undefined;
  installLastAt: string | undefined;
  installLastLogRelativeFilePath: string | undefined;
}) {
  const row = currentAppRow(artifactSHA, currentRows);
  // The exact-SHA query is still in flight — say so rather than disappearing.
  const loading = artifactSHA !== null && currentRows === undefined;
  // Same name resolution as the footer (STATBUS-422): ledger row, release
  // identity, then the install-time configured name bound to the artifact;
  // with only the commit proven, the SHA link beside it is the identity.
  const name =
    row?.display_name ??
    runningVersionDisplay(
      runningIdentity,
      artifactSHA,
      statbusConfig.fallbackVersion,
      statbusConfig.fallbackCommit
    ).name ??
    (artifactSHA ? "commit" : "unknown name");
  const releaseStatus = row?.release_status ?? runningIdentity?.release_status;

  const badge = loading ? (
    <Badge className="bg-gray-100 text-gray-600">
      <Loader2 className="mr-1 h-3 w-3 animate-spin" />
      Loading…
    </Badge>
  ) : row && row.state !== "completed" ? (
    // The ledger row exists but its install never completed — show the row's
    // true state, never relabelled "Running".
    <StateBadge
      state={row.state}
      label={upgradeStateLabel(row, row.display_state)}
    />
  ) : artifactSHA ? (
    // Completed row, or the artifact provably serves but has no matching
    // install record — either way this is what answers the browser.
    <StateBadge state="completed" label="Running" />
  ) : (
    <Badge className="bg-gray-100 text-gray-600">Unknown</Badge>
  );

  return (
    <Card className="mb-4 border-green-200 ring-2 ring-green-200">
      <CardHeader className="pb-3">
        <div className="flex items-start justify-between">
          <CardTitle className="flex items-center gap-2 text-base">
            {name}
            {artifactSHA && (
              <a
                href={`https://github.com/statisticsnorway/statbus/commit/${artifactSHA}`}
                target="_blank"
                rel="noopener noreferrer"
                className="font-mono text-xs font-normal text-muted-foreground hover:underline"
              >
                ({artifactSHA.substring(0, 8)})
              </a>
            )}
            {releaseStatus === "release" && (
              <Badge
                variant="outline"
                className="text-xs border-green-300 text-green-600"
              >
                release
              </Badge>
            )}
            {releaseStatus === "prerelease" && (
              <Badge
                variant="outline"
                className="text-xs border-blue-300 text-blue-600"
              >
                pre-release
              </Badge>
            )}
            {row && <ReleaseNotesLink upgrade={row} />}
          </CardTitle>
          {badge}
        </div>
      </CardHeader>
      <CardContent className="pt-0">
        <div className="mb-3 flex flex-wrap gap-4 text-xs text-muted-foreground">
          <span>Serving now</span>
          {row ? (
            <span>#{row.id}</span>
          ) : loading ? (
            <span>Resolving the install record…</span>
          ) : artifactSHA ? (
            <span>no matching install record</span>
          ) : (
            <span>responding artifact unknown</span>
          )}
          {row && (
            <span>
              Committed: {new Date(row.committed_at).toLocaleDateString()}
            </span>
          )}
          {row && <ScheduledLine upgrade={row} />}
          {row?.completed_at && (
            <span className="flex items-center gap-1">
              <CheckCircle2 className="h-3 w-3 text-green-600" />
              Completed: {new Date(row.completed_at).toLocaleString()}
              {row.completed_by && <> by {row.completed_by}</>}
            </span>
          )}
        </div>

        {/* Both of these are one line each: a collapsible would hide the whole
            content behind a click, so the label is simply bolded and the value
            shown after it. */}
        {artifactSHA && (
          <p className="text-xs text-muted-foreground">
            <span className="font-medium text-foreground">Commit:</span>{" "}
            <a
              href={`https://github.com/statisticsnorway/statbus/commit/${artifactSHA}`}
              target="_blank"
              rel="noopener noreferrer"
              className="font-mono hover:underline"
            >
              {artifactSHA}
            </a>
          </p>
        )}

        {!(installLastAt && !installIsLatestChange(installLastAt, row)) && (
          <p className="text-xs text-muted-foreground">
            {installLastAt ? (
              <>
                <span className="font-medium text-foreground">
                  Last ./sb install invocation:
                </span>{" "}
                {new Date(installLastAt).toLocaleString()}
                {installLastLogRelativeFilePath && (
                  <>
                    {" "}
                    (log:{" "}
                    <span className="font-mono">
                      {installLogPath(installLastLogRelativeFilePath)}
                    </span>
                    )
                  </>
                )}
              </>
            ) : (
              <span className="italic">
                (no ./sb install invocation recorded)
              </span>
            )}
          </p>
        )}

        {/* The serving release's log opens by itself only when its upgrade
            failed or was rolled back, the same rule as history cards; a healthy
            release keeps the card short and the log one click away. */}
        {row?.started_at && (
          <UpgradeLogViewer
            id={row.id}
            relPath={row.log_relative_file_path}
            defaultOpen={!!row.error || !!row.rolled_back_at}
          />
        )}

        {row?.changes && (
          <Collapsible>
            <CollapsibleTrigger className="flex items-center gap-1 text-xs text-muted-foreground hover:text-foreground">
              <ChevronDown className="h-3 w-3" />
              Changelog
            </CollapsibleTrigger>
            <CollapsibleContent className="mt-2 rounded-md bg-muted p-3 text-xs whitespace-pre-wrap [&_a]:text-blue-600 [&_a]:underline [&_a]:hover:text-blue-800">
              <ChangelogContent text={row.changes} />
            </CollapsibleContent>
          </Collapsible>
        )}
      </CardContent>
    </Card>
  );
}

/** The last ./sb install belongs on the serving release's card only when it
 *  came after that release was installed. An upgrade completed since then has
 *  its own log, and an older install's log beside it would read as that
 *  upgrade's (ck1crs). */
export function installIsLatestChange(
  installLastAt: string,
  row: Pick<Upgrade, "completed_at"> | null | undefined
): boolean {
  if (!row?.completed_at) return true;
  return new Date(installLastAt) >= new Date(row.completed_at);
}

/** A log name in the form every log has had since ac9968:
 *  <UTC time>-<row id>-<version>-<16 random base32>.log, in tmp/logs/
 *  (cli/internal/upgrade/progress.go RowLogName). */
const rowLogNameRe = /^\d{8}T\d{6}Z-\d+-.+-[a-z2-7]{16}\.log$/;

/** Where an install's log file lives: tmp/logs/ for a log named since
 *  ac9968; an earlier release wrote "0-<version>-<time>.log" under
 *  tmp/upgrade-logs/ and other install logs under tmp/install-logs/. */
export function installLogPath(relPath: string): string {
  if (rowLogNameRe.test(relPath)) return `tmp/logs/${relPath}`;
  return relPath.startsWith("0-")
    ? `tmp/upgrade-logs/${relPath}`
    : `tmp/install-logs/${relPath}`;
}

/** The URL of an upgrade row's log: Caddy serves tmp/logs/ as plain files at
 *  /logs/ (ac9968), so it reads with the database and app down. */
export function upgradeLogUrl(relPath: string): string {
  return `/logs/${relPath}`;
}

/** Fetches the upgrade's log file from Caddy (upgradeLogUrl) when the
 *  collapsible opens, shows the last 50 lines, and links the whole file.
 *  The row's log_relative_file_path column names the file. */
function UpgradeLogViewer({
  id,
  relPath,
  defaultOpen,
}: {
  id: number;
  relPath: string | null;
  defaultOpen: boolean;
}) {
  const [open, setOpen] = useState(defaultOpen);
  const [rawContent, setRawContent] = useState<string | null>(null);
  const [fetchError, setFetchError] = useState<string | null>(null);
  const [fetchStatus, setFetchStatus] = useState<number | null>(null);
  const [view, setView] = useState<UpgradeLogView>("summary");

  useGuardedEffect(
    () => {
      if (!open || !relPath || rawContent !== null || fetchError !== null)
        return;
      let cancelled = false;
      fetch(upgradeLogUrl(relPath), { credentials: "include" })
        .then(async (resp) => {
          if (!resp.ok) {
            // Remember the status so a genuine 404 renders as "not available
            // in this copy" (STATBUS-456) instead of a red error box.
            if (!cancelled) setFetchStatus(resp.status);
            throw new Error(`HTTP ${resp.status}`);
          }
          return resp.text();
        })
        .then((text) => {
          if (cancelled) return;
          setRawContent(text);
        })
        .catch((err) => {
          if (cancelled) return;
          setFetchError(describeError(err));
        });
      return () => {
        cancelled = true;
      };
    },
    [open, relPath, rawContent, fetchError],
    `UpgradesPage:log-fetch-${id}`
  );

  if (!relPath) {
    return (
      <div className="mt-2 text-xs italic text-muted-foreground">(no log)</div>
    );
  }

  const shownView =
    rawContent === null ? null : upgradeLogView(rawContent, view);
  const displayContent = fetchError
    ? upgradeLogFetchFailureText(fetchStatus, fetchError)
    : shownView === null
      ? "Loading..."
      : shownView.shown.join("\n");

  return (
    <Collapsible open={open} onOpenChange={setOpen} className="mt-2">
      <div className="flex items-center gap-3 text-xs text-muted-foreground">
        <CollapsibleTrigger className="flex items-center gap-1 hover:text-foreground">
          <ChevronDown className="h-3 w-3" />
          Log
        </CollapsibleTrigger>
        {open && shownView !== null && (
          <>
            <div
              className="inline-flex overflow-hidden rounded border"
              role="group"
              aria-label="Log view"
            >
              {(
                [
                  ["summary", "Summary"],
                  ["all", "All output"],
                ] as const
              ).map(([value, label]) => (
                <button
                  key={value}
                  type="button"
                  aria-pressed={view === value}
                  onClick={() => setView(value)}
                  className={
                    view === value
                      ? "bg-slate-700 px-2 py-0.5 text-white"
                      : "px-2 py-0.5 hover:text-foreground"
                  }
                >
                  {label}
                </button>
              ))}
            </div>
            <span>
              {shownView.total > shownView.shown.length
                ? `last ${shownView.shown.length} of ${shownView.total} lines`
                : `${shownView.total} lines`}
            </span>
          </>
        )}
        {open && fetchError === null && (
          <a
            href={upgradeLogUrl(relPath)}
            target="_blank"
            rel="noopener noreferrer"
            className="ml-auto text-blue-600 underline hover:text-blue-800"
          >
            Whole log ↗
          </a>
        )}
      </div>
      <CollapsibleContent className="mt-2">
        <div className="max-h-64 overflow-y-auto whitespace-pre-wrap rounded-md bg-slate-900 p-3 font-mono text-xs text-slate-100">
          {displayContent}
        </div>
      </CollapsibleContent>
    </Collapsible>
  );
}

/** Renders changelog text with URLs as clickable links and **bold** as <strong>. */
function ChangelogContent({ text }: { text: string }) {
  // Convert **text** to bold and URLs to links
  const parts = text.split(/(\*\*[^*]+\*\*|https?:\/\/[^\s)]+)/g);
  return (
    <>
      {parts.map((part, i) => {
        if (part.startsWith("**") && part.endsWith("**")) {
          return <strong key={i}>{part.slice(2, -2)}</strong>;
        }
        if (part.startsWith("http://") || part.startsWith("https://")) {
          return (
            <a key={i} href={part} target="_blank" rel="noopener noreferrer">
              {part}
            </a>
          );
        }
        return <span key={i}>{part}</span>;
      })}
    </>
  );
}

/**
 * Where an upgrade row's name links: a tagged version (release or release
 * candidate) to its GitHub release page, built from the tag the name shows;
 * an untagged edge commit to the commit (hzyejk, STATBUS-607).
 */
function upgradeVersionHref(u: Upgrade): string {
  const repo = "https://github.com/statisticsnorway/statbus";
  return u.commit_tags.includes(u.display_name)
    ? `${repo}/releases/tag/${u.display_name}`
    : `${repo}/commit/${u.commit_sha}`;
}

/**
 * When an upgrade was scheduled and by whom (68sey5): the signed-in user's
 * email, the operator or service that scheduled it, or unknown, as
 * public.scheduled_by reads it from the upgrade's state log.
 */
function ScheduledLine({ upgrade: u }: { upgrade: Upgrade }) {
  if (!u.scheduled_at) return null;
  return (
    <span className="flex items-center gap-1">
      <Calendar className="h-3 w-3" />
      Scheduled: {new Date(u.scheduled_at).toLocaleString()}
      {u.scheduled_by && <> by {u.scheduled_by}</>}
    </span>
  );
}

/**
 * The words "Release notes" linking a tagged version (release or release
 * candidate) to its GitHub release page, where its changes are listed. The
 * version name links there too, but reads as plain text until hovered, so the
 * link is also named in words (h9j48q). An untagged commit has no release page
 * and gets no link.
 */
function ReleaseNotesLink({ upgrade: u }: { upgrade: Upgrade }) {
  if (!u.commit_tags.includes(u.display_name)) return null;
  return (
    <a
      href={upgradeVersionHref(u)}
      target="_blank"
      rel="noopener noreferrer"
      className="inline-flex items-center gap-1 text-xs font-normal text-blue-600 underline hover:text-blue-800"
    >
      Release notes
      <ExternalLink className="h-3 w-3" />
    </a>
  );
}

function UpgradeCard({
  upgrade: u,
  status,
  variant,
  acting,
  canRestore,
  onScheduleNow,
  onUnschedule,
  onRefetch,
  onSkip,
  onDismiss,
  onRestore,
}: {
  upgrade: Upgrade;
  status: UpgradeState;
  variant?: "recommended" | "superseded";
  acting: boolean;
  canRestore: boolean;
  onScheduleNow: () => Promise<void>;
  onUnschedule: () => void;
  onRefetch: () => void;
  onSkip: () => void;
  onDismiss: () => void;
  onRestore: () => void;
}) {
  const isParked = isParkedUpgrade(u);
  const imageWaitSince = scheduledImageWaitSince(u);
  const scheduleAction = upgradeScheduleAction(u);
  const canRetry = scheduleAction === "rpc" && status !== "available";
  const restoreReattemptRequired = scheduleAction === "install";
  const installedAs = installedAsLabel(u.summary, u.display_name);
  const versionHref = upgradeVersionHref(u);

  return (
    <Card
      className={
        variant === "recommended"
          ? "ring-2 ring-blue-200 border-blue-200"
          : variant === "superseded"
            ? "border-muted opacity-80"
            : undefined
      }
    >
      <CardHeader className="pb-3">
        <div className="flex items-start justify-between">
          <div>
            <CardTitle className="text-base flex items-center gap-2">
              <a
                href={versionHref}
                target="_blank"
                rel="noopener noreferrer"
                className="hover:underline"
              >
                {u.display_name}
              </a>
              {u.release_status !== "commit" && (
                <a
                  href={`https://github.com/statisticsnorway/statbus/commit/${u.commit_sha}`}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="text-xs text-muted-foreground font-normal hover:underline"
                >
                  ({u.commit_sha.substring(0, 8)})
                </a>
              )}
              {variant === "recommended" && (
                <Badge
                  className="text-xs bg-blue-50 text-blue-700 border-blue-200"
                  variant="outline"
                >
                  Recommended
                </Badge>
              )}
              <a href={versionHref} target="_blank" rel="noopener noreferrer">
                <Badge
                  variant="outline"
                  className={
                    u.release_status === "release"
                      ? "text-xs border-green-300 text-green-600 hover:bg-green-50"
                      : u.release_status === "prerelease"
                        ? "text-xs border-blue-300 text-blue-600 hover:bg-blue-50"
                        : "text-xs border-gray-300 text-gray-500 hover:bg-gray-50"
                  }
                >
                  {u.release_status === "release"
                    ? "release"
                    : u.release_status === "prerelease"
                      ? "pre-release"
                      : "commit"}
                </Badge>
              </a>
              <ReleaseNotesLink upgrade={u} />
              {/* Two distinct readiness states, both verified against their
                  respective registries by the upgrader's discovery
                  cycle. Shown separately so an operator can tell which CI
                  workflow is still running (ci-images.yaml vs release.yaml)
                  and set realistic expectations. */}
              {u.state === "available" &&
                u.docker_images_status === "building" && (
                  <a
                    href={`https://github.com/statisticsnorway/statbus/commit/${u.commit_sha}/checks`}
                    target="_blank"
                    rel="noopener noreferrer"
                  >
                    <Badge
                      variant="outline"
                      className="text-xs border-amber-300 text-amber-600 hover:bg-amber-50"
                    >
                      <Loader2 className="mr-1 h-3 w-3 animate-spin" />
                      images building...
                    </Badge>
                  </a>
                )}
              {u.state === "available" &&
                u.docker_images_status === "failed" && (
                  <a
                    href={`https://github.com/statisticsnorway/statbus/commit/${u.commit_sha}/checks`}
                    target="_blank"
                    rel="noopener noreferrer"
                  >
                    <Badge
                      variant="outline"
                      className="text-xs border-red-300 text-red-600 hover:bg-red-50"
                    >
                      <XCircle className="mr-1 h-3 w-3" />
                      images failed
                    </Badge>
                  </a>
                )}
              {u.state === "available" &&
                u.release_status !== "commit" &&
                u.docker_images_status === "ready" &&
                u.release_builds_status === "building" && (
                  <Badge
                    variant="outline"
                    className="text-xs border-amber-300 text-amber-600"
                  >
                    <Loader2 className="mr-1 h-3 w-3 animate-spin" />
                    release artifacts building...
                  </Badge>
                )}
              {u.state === "available" &&
                u.release_status !== "commit" &&
                u.release_builds_status === "failed" && (
                  <a
                    href="https://github.com/statisticsnorway/statbus/actions/workflows/release.yaml"
                    target="_blank"
                    rel="noopener noreferrer"
                  >
                    <Badge
                      variant="outline"
                      className="text-xs border-red-300 text-red-600 hover:bg-red-50"
                    >
                      <XCircle className="mr-1 h-3 w-3" />
                      release build failed
                    </Badge>
                  </a>
                )}
              {u.has_migrations && (
                <Badge
                  variant="outline"
                  className="text-xs border-amber-300 text-amber-600"
                >
                  <Database className="mr-1 h-3 w-3" />
                  migrations
                </Badge>
              )}
            </CardTitle>
            {installedAs && (
              <CardDescription className="mt-1">{installedAs}</CardDescription>
            )}
          </div>
          <StateBadge
            state={status}
            label={upgradeStateLabel(u, u.display_state)}
          />
        </div>
      </CardHeader>
      <CardContent className="pt-0">
        {/* Meta info */}
        <div className="flex flex-wrap gap-4 text-xs text-muted-foreground mb-3">
          <span>#{u.id}</span>
          <span>
            Committed: {new Date(u.committed_at).toLocaleDateString()}
          </span>
          <ScheduledLine upgrade={u} />
          {u.completed_at && (
            <span className="flex items-center gap-1">
              <CheckCircle2 className="h-3 w-3 text-green-600" />
              Completed: {new Date(u.completed_at).toLocaleString()}
              {u.completed_by && <> by {u.completed_by}</>}
            </span>
          )}
        </div>

        {imageWaitSince && (
          <div className="mb-3 rounded-md border border-amber-200 bg-amber-50 p-3 text-sm text-amber-900">
            <p className="font-medium">
              Scheduled, waiting for images since{" "}
              {new Date(imageWaitSince).toLocaleString()}.
            </p>
            <p className="mt-1 text-xs">
              The upgrader keeps this operator request scheduled and will retry
              when publication finishes.
            </p>
          </div>
        )}

        {/* Error display */}
        {u.error && (
          <Collapsible defaultOpen>
            <CollapsibleTrigger className="flex items-center gap-1 text-sm font-medium text-red-800 hover:text-red-900">
              <ChevronDown className="h-3 w-3" />
              Error
            </CollapsibleTrigger>
            <CollapsibleContent className="mt-2 rounded-md border border-red-200 bg-red-50 p-3 text-sm text-red-800 whitespace-pre-wrap">
              {u.error}
            </CollapsibleContent>
          </Collapsible>
        )}

        {isParked && (
          <div className="mt-3 rounded-md border border-amber-200 bg-amber-50 p-3 text-sm text-amber-900">
            <p className="font-medium">
              Automatic retries are parked after {u.recovery_attempts} attempt
              {u.recovery_attempts === 1 ? "" : "s"}.
            </p>
            {u.recovery_parked_reason && (
              <p className="mt-1 whitespace-pre-wrap text-xs">
                {u.recovery_parked_reason}
              </p>
            )}
          </div>
        )}

        {restoreReattemptRequired && (
          <div className="mt-3 rounded-md border border-amber-200 bg-amber-50 p-3 text-sm text-amber-900">
            <p className="font-medium">Restore retry requires an operator.</p>
            <p className="mt-1 text-xs">
              This failed attempt retained its database backup. Repair the
              cause, then run{" "}
              <code className="font-mono">
                cd ~/statbus &amp;&amp; ./sb install
              </code>{" "}
              on the server to retry the restore safely.
            </p>
          </div>
        )}

        {/* Progress log: Caddy serves /logs/<file> read-only from tmp/logs/.
            We fetch on expand and show the last 50 lines. Opened by default
            on failures so the operator sees what happened without an extra
            click. Rendered once the upgrade has started or has a log (an
            ./sb install completes a row without starting it); "available"
            rows have nothing to show yet. */}
        {(u.started_at || u.log_relative_file_path) && (
          <UpgradeLogViewer
            id={u.id}
            relPath={u.log_relative_file_path}
            defaultOpen={!!u.error || !!u.rolled_back_at}
          />
        )}

        {/* Changelog */}
        {u.changes && (
          <Collapsible>
            <CollapsibleTrigger className="flex items-center gap-1 text-xs text-muted-foreground hover:text-foreground">
              <ChevronDown className="h-3 w-3" />
              Changelog
            </CollapsibleTrigger>
            <CollapsibleContent className="mt-2 rounded-md bg-muted p-3 text-xs whitespace-pre-wrap [&_a]:text-blue-600 [&_a]:underline [&_a]:hover:text-blue-800">
              <ChangelogContent text={u.changes} />
            </CollapsibleContent>
          </Collapsible>
        )}

        {/* Actions */}
        <div className="mt-3 flex gap-2">
          {status === "available" && (
            <>
              {u.docker_images_status !== "ready" ||
              (u.release_status !== "commit" &&
                u.release_builds_status !== "ready") ? (
                <span
                  className={`text-xs ${u.docker_images_status === "failed" || u.release_builds_status === "failed" ? "text-red-600" : "text-amber-600"}`}
                >
                  {u.docker_images_status === "failed"
                    ? "CI image build failed. Check the ci-images.yaml workflow for details."
                    : u.docker_images_status === "building"
                      ? "Images building... upgrade will be available when ci-images.yaml finishes."
                      : u.release_builds_status === "failed"
                        ? "Release build failed. Check the release.yaml workflow for details."
                        : "Release artifacts building... upgrade will be available when release.yaml finishes."}
                </span>
              ) : (
                <UpgradeNowConfirm
                  trigger={
                    <Button
                      size="sm"
                      variant={variant === "superseded" ? "outline" : "default"}
                      disabled={acting}
                    >
                      {acting ? (
                        <Loader2 className="mr-1.5 h-3.5 w-3.5 animate-spin" />
                      ) : (
                        <ArrowDownToLine className="mr-1.5 h-3.5 w-3.5" />
                      )}
                      {variant === "superseded"
                        ? "Install anyway"
                        : "Upgrade Now"}
                    </Button>
                  }
                  displayName={u.display_name}
                  hasMigrations={Boolean(u.has_migrations)}
                  superseded={variant === "superseded"}
                  onProceed={onScheduleNow}
                />
              )}
              <Button
                size="sm"
                variant="ghost"
                disabled={acting}
                onClick={onSkip}
              >
                <SkipForward className="mr-1.5 h-3.5 w-3.5" />
                Skip
              </Button>
            </>
          )}

          {status === "scheduled" && (
            <Button
              size="sm"
              variant="outline"
              disabled={acting}
              onClick={onUnschedule}
            >
              {acting ? (
                <Loader2 className="mr-1.5 h-3.5 w-3.5 animate-spin" />
              ) : (
                <Clock className="mr-1.5 h-3.5 w-3.5" />
              )}
              Unschedule
            </Button>
          )}

          {status === "in_progress" && !isParked && (
            <Badge className="bg-purple-100 text-purple-800">
              <Loader2 className="mr-1.5 h-3.5 w-3.5 animate-spin" />
              Upgrading...
            </Badge>
          )}

          {canRetry && (
            <Button
              size="sm"
              variant="default"
              disabled={acting}
              onClick={onScheduleNow}
            >
              {acting ? (
                <Loader2 className="mr-1.5 h-3.5 w-3.5 animate-spin" />
              ) : (
                <RotateCcw className="mr-1.5 h-3.5 w-3.5" />
              )}
              Retry
            </Button>
          )}

          {(status === "rolled_back" ||
            (status === "failed" && !restoreReattemptRequired)) && (
            <>
              <Button
                size="sm"
                variant="outline"
                disabled={acting}
                onClick={onDismiss}
              >
                {acting ? (
                  <Loader2 className="mr-1.5 h-3.5 w-3.5 animate-spin" />
                ) : (
                  <SkipForward className="mr-1.5 h-3.5 w-3.5" />
                )}
                Dismiss
              </Button>
              <Button size="sm" variant="ghost" asChild>
                <a
                  href={`https://github.com/statisticsnorway/statbus/issues/new?title=${encodeURIComponent(`Upgrade failed: ${u.display_name}`)}&body=${encodeURIComponent(`## Upgrade Failure Report\n\n**Version:** ${u.display_name}\n**Commit:** ${u.commit_sha}\n**From:** ${u.from_commit_version ?? "unknown"}\n**Error:** ${u.error}\n**Date:** ${u.started_at}`)}`}
                  target="_blank"
                  rel="noopener noreferrer"
                >
                  <XCircle className="mr-1.5 h-3.5 w-3.5" />
                  Report Issue
                </a>
              </Button>
            </>
          )}

          {status === "skipped" && canRestore && (
            <Button
              size="sm"
              variant="outline"
              disabled={acting}
              onClick={onRestore}
            >
              {acting ? (
                <Loader2 className="mr-1.5 h-3.5 w-3.5 animate-spin" />
              ) : (
                <RotateCcw className="mr-1.5 h-3.5 w-3.5" />
              )}
              Restore
            </Button>
          )}
        </div>
      </CardContent>
    </Card>
  );
}
