/**
 * What the Log panel on /admin/upgrades shows of an upgrade's log file
 * (td72fg, ac9968). The file mixes the upgrade's own messages ("M" lines)
 * with what its tools printed ("O"/"E" lines: migrate, docker, rsync) and a
 * legend ("#" lines). The panel offers two views of it, Summary and All
 * output, and shows the end of the chosen view: the most recent lines are the
 * ones an operator follows during an upgrade, and the whole file opens in its
 * own tab.
 */
export type UpgradeLogView = "summary" | "all";

/** How many lines of the chosen view the panel shows, from the end. */
export const UPGRADE_LOG_TAIL_LINES = 50;

/**
 * The lines of the chosen view and how many lines the view has in total, so
 * the panel can say "last 50 of 287 lines". Summary is the upgrade's own
 * messages with their "M " prefix removed; a log written before those
 * prefixes existed has none, so its Summary is every line, as All output is.
 */
export function upgradeLogView(
  content: string,
  view: UpgradeLogView
): { shown: string[]; total: number } {
  const all = content.split("\n");
  if (all.length > 0 && all[all.length - 1] === "") all.pop();
  const summary = all.filter((l) => l.startsWith("M ")).map((l) => l.slice(2));
  const lines = view === "summary" && summary.length > 0 ? summary : all;
  return { shown: lines.slice(-UPGRADE_LOG_TAIL_LINES), total: lines.length };
}
