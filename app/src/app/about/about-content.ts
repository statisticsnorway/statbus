/**
 * The About page's guides and links (4tab5b). The guides are chosen from doc/ for their reader
 * (users, operators), from the inventory in task 4tab5b, and link to the documents of the version
 * this installation runs; until chosen, a section says so. statbus.org comes first under "More",
 * the source code last (owner 2026-11-29 14:38).
 */
export interface AboutGuide {
  title: string;
  summary: string;
  href: string;
}

export const ABOUT_GUIDES: { using: readonly AboutGuide[]; operating: readonly AboutGuide[] } = {
  using: [],
  operating: [],
};

export const ABOUT_LINKS: readonly (AboutGuide & { kind: "home" | "source" })[] = [
  {
    kind: "home",
    title: "statbus.org",
    summary: "What StatBus is, who uses it, and news of the project.",
    href: "https://www.statbus.org",
  },
  {
    kind: "source",
    title: "Source code on GitHub",
    summary: "StatBus is open source: its code, its releases and its issue tracker.",
    href: "https://github.com/statisticsnorway/statbus",
  },
];
