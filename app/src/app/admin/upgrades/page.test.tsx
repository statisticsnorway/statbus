/**
 * Render tests for the admin Upgrades page (STATBUS-455).
 *
 * The app's Jest environment is node (no jsdom/testing-library), so these
 * render the page with renderToStaticMarkup: SWR is fed through fallback
 * data (effects never run, nothing fetches) and the jotai atoms are seeded
 * into an isolated store. Radix Collapsible unmounts closed content, so the
 * assertions target what is actually visible: the Running card's header,
 * meta, disclosures and the log's open state, plus the History header pills.
 * Pill filtering and running-row exclusion are pinned by
 * upgrade-history.test.ts.
 */
import { renderToStaticMarkup } from "react-dom/server";
import { Provider, createStore } from "jotai";
import { SWRConfig } from "swr";
import UpgradesPage, {
  type Upgrade,
  installIsLatestChange,
  installLogPath,
} from "./page";
import { artifactSHAAtom, runningIdentityAtom } from "@/atoms/running-identity";
import type { RunningIdentity } from "@/lib/running-identity";
import type { SystemInfoRow } from "./install-failure-banner";

const RUNNING_SHA = "bce5bf39b73fcb87ee55900fab927c36872e23c0";

const LIST_KEY =
  "/rest/upgrade?select=*,display_name,display_state,scheduled_by,completed_by&order=committed_at.desc&limit=100";
const SYSTEM_INFO_KEY = "/rest/system_info";
const currentKey = (sha: string) =>
  `/rest/upgrade?select=*,display_name,display_state,scheduled_by,completed_by&commit_sha=eq.${sha}`;

function makeUpgrade(overrides: Partial<Upgrade>): Upgrade {
  return {
    id: 1,
    commit_sha: "0".repeat(40),
    committed_at: "2026-10-01T00:00:00Z",
    commit_tags: [],
    release_status: "commit",
    display_name: "edge commit",
    display_state: "Available",
    scheduled_by: null,
    completed_by: null,
    state: "available",
    summary: "",
    changes: null,
    has_migrations: false,
    from_commit_version: null,
    scheduled_at: null,
    started_at: null,
    completed_at: null,
    error: null,
    log_relative_file_path: null,
    rolled_back_at: null,
    docker_images_status: "ready",
    release_builds_status: "ready",
    skipped_at: null,
    dismissed_at: null,
    superseded_at: null,
    docker_images_downloaded: false,
    backup_path: null,
    recovery_attempts: 0,
    recovery_parked_at: null,
    recovery_parked_reason: null,
    ...overrides,
  };
}

const runningRow = makeUpgrade({
  id: 227495,
  commit_sha: RUNNING_SHA,
  state: "completed",
  display_name: "v2026.10.0-rc.20",
  display_state: "Completed",
  release_status: "prerelease",
  commit_tags: ["v2026.10.0-rc.20"],
  committed_at: "2026-10-07T09:00:00Z",
  scheduled_at: "2026-10-07T09:50:28Z",
  started_at: "2026-10-07T09:50:40Z",
  completed_at: "2026-10-07T09:51:32Z",
  log_relative_file_path: "v2026.10.0-rc.20-20261007T095040Z.log",
  changes: "Some changelog text",
});

const olderCompleted = makeUpgrade({
  id: 227400,
  state: "completed",
  display_name: "v2026.09.0",
  display_state: "Completed",
  release_status: "release",
  completed_at: "2026-09-01T10:00:00Z",
  started_at: "2026-09-01T09:00:00Z",
});
const supersededRow = makeUpgrade({
  id: 227300,
  state: "superseded",
  display_name: "v2026.08.0",
  display_state: "Superseded",
});
const skippedRow = makeUpgrade({
  id: 227200,
  state: "skipped",
  display_name: "v2026.07.0",
  display_state: "Skipped",
});

const runningIdentity: RunningIdentity = {
  commit_sha: RUNNING_SHA,
  resolved_name: "v2026.10.0-rc.20",
  release_status: "prerelease",
  build_name: null,
};

const systemInfoRows: SystemInfoRow[] = [
  { key: "upgrade_channel", value: "prerelease", updated_at: "2026-10-07" },
  {
    key: "install_last_at",
    value: "2026-10-08T08:30:49Z",
    updated_at: "2026-10-06",
  },
  {
    key: "install_last_log_relative_file_path",
    value: "v2026.10.0-rc.16-20261006T083000Z.log",
    updated_at: "2026-10-06",
  },
];

function renderPage({
  artifactSHA = RUNNING_SHA as string | null,
  identity = null as RunningIdentity | null,
  currentRows,
  rows,
}: {
  artifactSHA?: string | null;
  identity?: RunningIdentity | null;
  currentRows?: Upgrade[];
  rows: Upgrade[];
}): string {
  const store = createStore();
  store.set(artifactSHAAtom, artifactSHA);
  if (identity) store.set(runningIdentityAtom, identity);
  const fallback: Record<string, unknown> = {
    [LIST_KEY]: rows,
    [SYSTEM_INFO_KEY]: { rows: systemInfoRows, observedAt: 0 },
  };
  if (artifactSHA && currentRows !== undefined) {
    fallback[currentKey(artifactSHA)] = currentRows;
  }
  return renderToStaticMarkup(
    <SWRConfig value={{ fallback, provider: () => new Map() }}>
      <Provider store={store}>
        <UpgradesPage />
      </Provider>
    </SWRConfig>
  );
}

/** The open state of the first "Log" disclosure in the page (the serving
 *  release's), read from the trigger Radix renders. */
function logTriggerState(html: string): string | undefined {
  return html.match(
    /data-state="(open|closed)"[^>]*>(?:<svg[\s\S]*?<\/svg>)?Log</
  )?.[1];
}

test("the serving release's log opens by itself when its upgrade failed or was rolled back", () => {
  const failed = makeUpgrade({ ...runningRow, error: "migration 42 failed" });
  expect(
    logTriggerState(renderPage({ currentRows: [failed], rows: [failed] }))
  ).toBe("open");
  const rolledBack = makeUpgrade({
    ...runningRow,
    rolled_back_at: "2026-10-07T09:52:00Z",
  });
  expect(
    logTriggerState(
      renderPage({ currentRows: [rolledBack], rows: [rolledBack] })
    )
  ).toBe("open");
});

test("serving release renders as one Running card with id, meta, disclosures and a closed log", () => {
  const html = renderPage({
    currentRows: [runningRow],
    rows: [runningRow, olderCompleted, supersededRow, skippedRow],
  });

  // Card header: name, short SHA, real state badge.
  expect(html).toContain("v2026.10.0-rc.20");
  expect(html).toContain("(bce5bf39)");
  expect(html).toContain("pre-release");
  expect(html).toContain(">Running<");

  // Serving line + id + Committed/Scheduled/Completed.
  expect(html).toContain("Serving now");
  expect(html).toContain("227495");
  expect(html).toContain("Committed:");
  expect(html).toContain("Scheduled:");
  expect(html).toContain("Completed:");

  // Both one-line facts are shown inline with a bolded label — collapsing a
  // single line hid the entire content behind a click.
  expect(html).toContain("Commit:");
  expect(html).toContain("bce5bf39b73fcb87ee55900fab927c36872e23c0");
  expect(html).toContain("Last ./sb install invocation:");
  expect(html).not.toContain(">Details<");
  expect(html).not.toContain(">Installs<");
  expect(html).not.toContain("Currently responding app");

  // Log closed for a healthy serving release: the operator opens it on demand.
  expect(logTriggerState(html)).toBe("closed");

  // Changelog collapsed.
  expect(html).toContain("Changelog");
  expect(html).not.toContain("Some changelog text");

  // History header: exactly "History", pills, no counts.
  expect(html).toContain(">History<");
  expect(html).toContain(">Completed<");
  expect(html).toContain(">Superseded<");
  expect(html).toContain(">Skipped<");
  expect(html).toContain(">Dismissed<");
  expect(html).toContain(">All<");
  expect(html).not.toContain(">Applied<");
  expect(html).not.toContain("applied ·");

  // History is collapsed by default: its rows are not in the markup.
  expect(html).not.toContain("v2026.09.0");
});

test("no unique exact-SHA row still renders the card with an honest gap note", () => {
  const html = renderPage({
    identity: runningIdentity,
    currentRows: [],
    rows: [olderCompleted],
  });
  expect(html).toContain("no matching install record");
  // The artifact provably serves, so the card is still the Running card and
  // falls back to the identity-proven name.
  expect(html).toContain(">Running<");
  expect(html).toContain("v2026.10.0-rc.20");
});

test("a matched but non-completed row shows its true state, never Running", () => {
  const failedRow = makeUpgrade({
    id: 227495,
    commit_sha: RUNNING_SHA,
    state: "failed",
    display_name: "v2026.10.0-rc.20",
    display_state: "Failed",
    release_status: "prerelease",
    started_at: "2026-10-07T09:50:40Z",
    error: "boom",
  });
  const html = renderPage({ currentRows: [failedRow], rows: [failedRow] });
  expect(html).toContain(">Failed<");
  expect(html).not.toContain(">Running<");
});

test("the card shows a loading state while the exact-SHA query is in flight", () => {
  const html = renderPage({ rows: [olderCompleted] });
  expect(html).toContain("Loading");
  expect(html).toContain("Resolving the install record");
  expect(html).not.toContain(">Running<");
});

test("without a proven artifact the card says unknown instead of disappearing", () => {
  const html = renderPage({ artifactSHA: null, rows: [olderCompleted] });
  expect(html).toContain(">Unknown<");
  expect(html).toContain("responding artifact unknown");
});

test("the running row is lifted out of History entirely", () => {
  // With the running row as the only history-state row, exclusion leaves
  // History empty and the section disappears — the row appears only in the
  // Running card.
  const html = renderPage({ currentRows: [runningRow], rows: [runningRow] });
  expect(html).toContain(">Running<");
  expect(html).not.toContain(">History<");
  expect(html).not.toContain(">Completed<");
});

// hzyejk (STATBUS-607): a version's name links to its GitHub release, built
// from the tag; nothing stores the address.
test("a tagged upgrade row links its name to the release, release candidates included", () => {
  const candidate = makeUpgrade({
    id: 227600,
    commit_sha: "a".repeat(40),
    committed_at: "2026-10-08T09:00:00Z",
    commit_tags: ["v2026.10.0-rc.21"],
    release_status: "prerelease",
    display_name: "v2026.10.0-rc.21",
    state: "available",
  });
  const html = renderPage({
    currentRows: [runningRow],
    rows: [candidate, runningRow],
  });
  // The name itself is the link (the badge beside it links too).
  expect(html).toMatch(
    /href="https:\/\/github\.com\/statisticsnorway\/statbus\/releases\/tag\/v2026\.10\.0-rc\.21"[^>]*>v2026\.10\.0-rc\.21<\/a>/
  );
});

test("a failed upgrade row offers Report Issue", () => {
  const failed = makeUpgrade({
    id: 227601,
    commit_sha: "b".repeat(40),
    committed_at: "2026-10-08T10:00:00Z",
    commit_tags: ["v2026.10.0-rc.22"],
    release_status: "prerelease",
    display_name: "v2026.10.0-rc.22",
    display_state: "Failed",
    state: "failed",
    started_at: "2026-10-08T10:05:00Z",
    error: "migration 42 failed",
  });
  const html = renderPage({
    currentRows: [runningRow],
    rows: [failed, runningRow],
  });
  expect(html).toContain(">Failed<");
  expect(html).toContain("Report Issue");
});

// ac9968: an upgrade's log links to the plain file Caddy serves at /logs/,
// which reads with the database and app down.
test("a failed upgrade row links its whole log at /logs/<name>", () => {
  const name = "20261008T100500Z-227601-v2026.10.0-rc.22-q7k2m5x4w3p6d3n6.log";
  const failed = makeUpgrade({
    id: 227601,
    commit_sha: "b".repeat(40),
    committed_at: "2026-10-08T10:00:00Z",
    commit_tags: ["v2026.10.0-rc.22"],
    release_status: "prerelease",
    display_name: "v2026.10.0-rc.22",
    display_state: "Failed",
    state: "failed",
    started_at: "2026-10-08T10:05:00Z",
    error: "migration 42 failed",
    log_relative_file_path: name,
  });
  const html = renderPage({
    currentRows: [runningRow],
    rows: [failed, runningRow],
  });
  expect(html).toContain(`href="/logs/${name}"`);
});

// h9j48q: the serving card and an upgrade card name a tagged version's release
// notes in words, linking to its GitHub release; the version name alone was a
// link only on hover, and the serving card's name was no link at all.
test("the serving card and an upgrade card show a Release notes link for a tagged version", () => {
  const release = makeUpgrade({
    id: 227601,
    commit_sha: "c".repeat(40),
    committed_at: "2026-10-09T09:00:00Z",
    commit_tags: ["v2026.10.1-rc.01", "v2026.10.1"],
    release_status: "release",
    display_name: "v2026.10.1",
    state: "available",
  });
  const html = renderPage({
    currentRows: [runningRow],
    rows: [release, runningRow],
  });
  const releaseNotes = (tag: string) =>
    new RegExp(
      `href="https://github\\.com/statisticsnorway/statbus/releases/tag/${tag.replace(/\./g, "\\.")}"[^>]*>(<[^>]+>)*Release notes`
    );
  expect(html).toMatch(releaseNotes("v2026.10.0-rc.20"));
  expect(html).toMatch(releaseNotes("v2026.10.1"));
});

// 68sey5: the serving card and an upgrade card name who scheduled the upgrade
// beside when (public.scheduled_by from the state log).
test("the serving card and an upgrade card name who scheduled the upgrade", () => {
  const served = { ...runningRow, scheduled_by: "erik@example.org" };
  const scheduled = makeUpgrade({
    id: 227602,
    commit_sha: "d".repeat(40),
    committed_at: "2026-10-09T09:00:00Z",
    commit_tags: ["v2026.10.1-rc.01"],
    release_status: "prerelease",
    display_name: "v2026.10.1-rc.01",
    display_state: "Scheduled",
    state: "scheduled",
    scheduled_at: "2026-10-09T10:00:00Z",
    scheduled_by: "operator-445",
  });
  const html = renderPage({
    currentRows: [served],
    rows: [scheduled, served],
  });
  expect(html).toMatch(/Scheduled: [^<]+ by erik@example\.org</);
  expect(html).toMatch(/Scheduled: [^<]+ by operator-445</);
});

// 13jcq7: an upgrade completed without being scheduled (dev's deploy by ./sb
// install, or the upgrade service on its own) names who completed it.
test("the serving card names who completed the upgrade", () => {
  for (const who of ["./sb install", "upgrade-service"]) {
    const served = {
      ...runningRow,
      completed_at: "2026-10-09T09:52:00Z",
      completed_by: who,
    };
    const html = renderPage({ currentRows: [served], rows: [served] });
    expect(html).toContain(` by ${who}</span>`);
  }
});

// ck1crs: an upgrade completed after the last ./sb install has its own log;
// the install's line leaves the serving card then, and an install that came
// later stays on it.
test("the last ./sb install shows on the serving card only when it came after that release", () => {
  const upgradedLater = makeUpgrade({
    ...runningRow,
    completed_at: "2026-10-09T09:52:00Z",
  });
  expect(
    renderPage({ currentRows: [upgradedLater], rows: [upgradedLater] })
  ).not.toContain("Last ./sb install invocation:");
  expect(installIsLatestChange("2026-10-08T08:30:49Z", upgradedLater)).toBe(
    false
  );
  expect(installIsLatestChange("2026-10-10T00:00:00Z", upgradedLater)).toBe(
    true
  );
  expect(installIsLatestChange("2026-10-06T08:30:49Z", undefined)).toBe(true);
});

test("an install log is named in the folder it was written to", () => {
  expect(
    installLogPath("20261203T113000Z-0-v2026.12.2-rc.05-q7k2m5x4w3p6d3n6.log")
  ).toBe("tmp/logs/20261203T113000Z-0-v2026.12.2-rc.05-q7k2m5x4w3p6d3n6.log");
  expect(installLogPath("0-v2026.12.2-rc.01-20261202T210149Z.log")).toBe(
    "tmp/upgrade-logs/0-v2026.12.2-rc.01-20261202T210149Z.log"
  );
  expect(installLogPath("v2026.10.0-rc.16-20261006T083000Z.log")).toBe(
    "tmp/install-logs/v2026.10.0-rc.16-20261006T083000Z.log"
  );
});

test("a check that could not reach GitHub says so in the header", () => {
  systemInfoRows.push({
    key: "upgrade_last_discover_error",
    value:
      "cannot reach github.com: this server has no connection to the internet (connection refused)",
    updated_at: "2026-10-07",
  });
  try {
    const html = renderPage({ currentRows: [runningRow], rows: [runningRow] });
    expect(html).toContain(
      "Check failed: cannot reach github.com: this server has no connection to the internet"
    );
  } finally {
    systemInfoRows.pop();
  }
});
