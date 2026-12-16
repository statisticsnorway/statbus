/**
 * Tests for the upgrade-log fetch failure wording (STATBUS-456 A3, 13jcq7).
 *
 * A 404 means the row's log file is not on this server: a restored dump
 * without its companion archive, or a log pruned or lost on the live server.
 * The statement is true for both, so it names no cause. Any other failure
 * keeps its real message.
 */
import { upgradeLogFetchFailureText } from "./upgrade-log-message";

describe("upgradeLogFetchFailureText", () => {
  test("HTTP 404 states that the log file is not on this server", () => {
    expect(upgradeLogFetchFailureText(404, "HTTP 404")).toBe(
      "This upgrade's log file is not on this server."
    );
  });

  test("a non-404 HTTP failure keeps its real error message", () => {
    expect(upgradeLogFetchFailureText(500, "HTTP 500")).toBe(
      "Failed to load log: HTTP 500"
    );
    expect(upgradeLogFetchFailureText(403, "HTTP 403")).toBe(
      "Failed to load log: HTTP 403"
    );
  });

  test("a network failure (no status) keeps its real error message", () => {
    expect(upgradeLogFetchFailureText(null, "fetch failed")).toBe(
      "Failed to load log: fetch failed"
    );
  });
});
