import { readFileSync, existsSync } from "node:fs";
import { join } from "node:path";
import { OPERATOR_GUIDES, USER_GUIDES } from "./guides";

// 4tab5b, owner 2026-11-29 18:01: every guide on the About page opens something concrete. The
// About page links each guide at the running version, and each version carries its own doc/, so
// checking the files of the version under test checks the links its About page will show. In the
// checkout doc/ sits beside app/; the CI test image has /app, with the repository's doc/ mounted at
// /doc (.github/workflows/app_build_and_lint-workflow.yaml).
const appRoot = join(__dirname, "..", "..", "..");
const repoRoot = join(appRoot, "..");

/** GitHub's anchor for a heading: lower case, punctuation dropped, spaces to dashes. */
function anchorOf(heading: string): string {
  return heading
    .trim()
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\- ]/gu, "")
    .replace(/ /g, "-");
}

describe("About's guides", () => {
  it.each([...USER_GUIDES, ...OPERATOR_GUIDES].map((g) => [g.title, g.path]))("%s opens %s", (_, path) => {
    const [file, anchor] = path.split("#");
    const filePath = join(repoRoot, file);
    expect(existsSync(filePath)).toBe(true);
    if (anchor) {
      const headings = [...readFileSync(filePath, "utf8").matchAll(/^#{1,6}\s+(.+?)\s*#*$/gm)].map((m) => anchorOf(m[1]));
      expect(headings).toContain(anchor);
    }
  });
});
