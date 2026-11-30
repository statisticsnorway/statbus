import { docAtVersion, runningDocsRef } from "./running-identity";

// 4tab5b, owner 2026-11-29 14:38: the guides follow the installation and are up to date with it, so
// a guide opens as it reads in the version running here.
describe("runningDocsRef", () => {
  const BCE = "bce5bf39b73fcb87ee55900fab927c36872e23c0";

  it("names a release's tag, a build's exact commit, and master only when nothing is known", () => {
    expect([
      runningDocsRef({ commit_sha: BCE, resolved_name: "v2026.10.0", release_status: "release", build_name: null }, BCE),
      runningDocsRef(null, BCE, "v2026.10.0-48-gd7ae1f231", "bce5bf39"),
      runningDocsRef(null, null),
    ]).toEqual(["v2026.10.0", BCE, "master"]);
  });

  it("opens a guide at that ref on GitHub", () => {
    expect(docAtVersion("v2026.10.0", "doc/USAGE.md")).toBe("https://github.com/statisticsnorway/statbus/blob/v2026.10.0/doc/USAGE.md");
  });
});
