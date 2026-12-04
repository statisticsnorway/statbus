/**
 * What a person does about an import error, by the error's kind. An error message leads with the
 * name of its kind ("Identifier mismatch: ..."), set where analysis writes it
 * (import.analyse_external_idents, import.analyse_identifier_correction). The message says what was
 * found; the help here says what to do about it, so the message itself stays a plain statement.
 */
export interface IssueHelp {
  /** The kind, as the message names it. */
  kind: string;
  /** What the problem means, in one or two sentences. */
  meaning: string;
  /** The question the person answers before choosing a fix. */
  decide: string;
  /** The fixes to choose from, in order. */
  fixes: string[];
}

const RERUN = "Then run this job again: Clone settings and upload, from the job's menu or the command palette.";
const CORRECTION =
  "Download Identifier clashes from this job's Download menu, write the right value in the identifier's column and why in notes, and upload it with Create job to correct identifiers (command palette).";

export const ISSUE_HELP: readonly IssueHelp[] = [
  {
    kind: "Identifier mismatch",
    meaning:
      "The file finds a unit by one identifier, but gives another identifier a value that differs from the one stored on that unit. An import never changes a stored identifier.",
    decide:
      "Which value is right, the file's or the stored one? Use what you know besides the file: the register, the unit's name, address and history.",
    fixes: [
      `The file is wrong: correct the value in your file. ${RERUN}`,
      `The stored value is wrong: ${CORRECTION} ${RERUN}`,
    ],
  },
  {
    kind: "Identifier conflict",
    meaning:
      "The file's identifiers find different units: each identifier is stored on another unit, so the row cannot say which unit it is about.",
    decide:
      "Which unit is the row about? Compare the units' names and identifiers with what you know about the unit in the file.",
    fixes: [
      `The file mixes two units' identifiers: correct your file so every identifier in the row belongs to the same unit. ${RERUN}`,
      `A stored identifier is on the wrong unit: ${CORRECTION} When two units have each other's values, correct both in the same file (a swap). ${RERUN}`,
    ],
  },
  {
    kind: "Identifier taken",
    meaning: "The new value is already stored on another unit, and this file does not give that unit a new value.",
    decide: "Does the other unit really hold this value, or is your new value wrong?",
    fixes: [
      "Your new value is wrong: correct it in the file and upload again.",
      "The other unit's value is wrong too: add a row for it in the same file with its right value, so both change together (a swap).",
    ],
  },
];

/** The help for an error message, found by the kind it leads with; null when there is none. */
export function issueHelpFor(message: string): IssueHelp | null {
  const kind = /^([^:]{3,60}):/.exec(message)?.[1];
  return ISSUE_HELP.find((h) => h.kind === kind) ?? null;
}

/**
 * The "What now" sheet of an Identifier clashes Excel download: the mindset for filling it in. Each
 * row of the file is a unit whose identifiers clashed in the failed job; the person decides, unit by
 * unit, which value is right, before anything is changed.
 */
export const IDENTIFIER_CLASH_FILE_GUIDE: readonly string[] = [
  "What now: each row is a unit whose identifiers clashed in the failed job.",
  "",
  "For each row, decide which value is right. Use what you know besides the file: the register, the unit's name, address and history.",
  "  <code>_existing is the value stored on the unit now.",
  "  <code>_upload is the value the failed file gave.",
  "  <code> is empty: write the right value here.",
  "  notes: write why. It is kept in the unit's notes with the change.",
  "",
  "If the failed file was wrong, not the stored value: delete the row here, and correct the failed file instead.",
  "When two units have each other's values, keep both rows: they change together (a swap).",
  "",
  "Then upload this file with Create job to correct identifiers (command palette).",
  "Finally run the failed job again with Clone settings and upload.",
  "",
  ...ISSUE_HELP.flatMap((h) => [
    `${h.kind}: ${h.meaning}`,
    `  ${h.decide}`,
    ...h.fixes.map((f, i) => `  ${i + 1}. ${f}`),
    "",
  ]),
];
