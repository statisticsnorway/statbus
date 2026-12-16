/**
 * Display text for a failed upgrade-log fetch (STATBUS-456 A3, 13jcq7).
 *
 * An HTTP 404 means the row's log file is not on this server: a database
 * restored here without its companion archive, or a log pruned or lost on
 * this server. The text is true for every such case, so it names no cause,
 * and it renders as a plain statement rather than a red "Failed to load log"
 * box. Any other failure (network, 5xx, ...) keeps its real error message.
 */
export function upgradeLogFetchFailureText(
  status: number | null,
  message: string
): string {
  if (status === 404) {
    return "This upgrade's log file is not on this server.";
  }
  return `Failed to load log: ${message}`;
}
