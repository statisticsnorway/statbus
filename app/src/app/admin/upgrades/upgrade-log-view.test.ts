/**
 * The Log panel's two views of an upgrade log and the count it states
 * ("last 50 of 287 lines").
 */
import { upgradeLogView } from "./upgrade-log-view";

const log = [
  "# Statbus upgrade log v1",
  "M 00:12:56 Applying migration 1_a.up.sql ...",
  "O migrate 00:12:56 NOTICE: something",
  "M 00:12:56 ... ok (191ms)",
  "E docker-compose 00:12:57  Container db Running",
  "",
].join("\n");

describe("upgradeLogView", () => {
  test("Summary is the upgrade's own messages without their prefix", () => {
    expect(upgradeLogView(log, "summary")).toEqual({
      shown: [
        "00:12:56 Applying migration 1_a.up.sql ...",
        "00:12:56 ... ok (191ms)",
      ],
      total: 2,
    });
  });

  test("All output is every line of the file", () => {
    const { shown, total } = upgradeLogView(log, "all");
    expect(total).toBe(5);
    expect(shown[2]).toBe("O migrate 00:12:56 NOTICE: something");
  });

  test("each view shows its last 50 lines and counts them all", () => {
    const long = Array.from(
      { length: 287 },
      (_, i) => `M 00:00:00 step ${i}`
    ).join("\n");
    const { shown, total } = upgradeLogView(long, "summary");
    expect(total).toBe(287);
    expect(shown).toHaveLength(50);
    expect(shown[0]).toBe("00:00:00 step 237");
  });

  test("a log from before the M prefix has its every line as Summary", () => {
    expect(upgradeLogView("line one\nline two\n", "summary")).toEqual({
      shown: ["line one", "line two"],
      total: 2,
    });
  });
});
