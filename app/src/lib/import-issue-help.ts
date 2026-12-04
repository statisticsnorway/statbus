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
  /** The fixes to choose from, one per answer to the question. */
  choices: IssueChoice[];
}

/**
 * One fix: the answer it follows from, then the steps in the order they are clicked. A step writes
 * what is clicked in **bold**, word for word as the screen shows it (the Download menu,
 * components/import-job-download-menu.tsx; the command palette, command-palette.tsx), and
 * {palette} for the palette's keys, which depend on the computer (shortcutLabel). {units} stands for
 * links to the units the message names (unitsInMessage), each opening the unit's General info page.
 */
export interface IssueChoice {
  when: string;
  steps: string[];
}

const OPEN_PALETTE = "Open the command palette (**{palette}**)";
const DOWNLOAD_CLASHES =
  "On this job's page, click **Download** above the table, and under **Identifier clashes** choose **Excel (.xlsx)** or **CSV**.";
const FILL_IN =
  "In the file, on each line choose **fix**: **existing** when the stored value is wrong, **upload** when the failed file was wrong. Write the right value in the identifier's column (for example **tax_ident**), and why in **notes**.";
const CORRECT = `On this job's page, ${OPEN_PALETTE.toLowerCase()}, choose **Create job to correct identifiers**, and upload the file.`;
const APPLY = "When the correction job has finished, click **Apply corrections to job …** on its page: a new job runs this job's rows that failed on an identifier again, with the upload fixes written in. This job stays as it is.";
const RERUN_SAME = `Back on this job's page, ${OPEN_PALETTE.toLowerCase()} and choose **Clone identifier error rows…**: the rows that failed on an identifier run again.`;
const ON_THE_UNIT = [
  "Open {units}, and click the pencil next to the identifier.",
  "Write the right value, and a note on why (optional: without one, the unit's notes say who changed it), then click **Save**.",
];
const UPLOAD_CORRECTED = `On this job's page, ${OPEN_PALETTE.toLowerCase()}, choose **Clone settings…**, and upload the corrected file.`;

export const ISSUE_HELP: readonly IssueHelp[] = [
  {
    kind: "Identifier mismatch",
    meaning:
      "The file finds a unit by one identifier, but gives another identifier a value that differs from the one stored on that unit. An import never changes a stored identifier.",
    decide:
      "Which value is right, the file's or the stored one? Use what you know besides the file: the register, the unit's name, address and history.",
    choices: [
      {
        when: "If the file is wrong",
        steps: ["Correct the value in your file.", UPLOAD_CORRECTED],
      },
      {
        when: "If the stored value is wrong, for one or a few units",
        steps: [...ON_THE_UNIT, RERUN_SAME],
      },
      {
        when: "If the stored value is wrong, for many units",
        steps: [DOWNLOAD_CLASHES, FILL_IN, CORRECT, APPLY],
      },
    ],
  },
  {
    kind: "Identifier conflict",
    meaning:
      "The file's identifiers find different units: each identifier is stored on another unit, so the row cannot say which unit it is about.",
    decide:
      "Which unit is the row about? Compare the units' names and identifiers with what you know about the unit in the file.",
    choices: [
      {
        when: "If the file mixes two units' identifiers",
        steps: ["Correct the row in your file, so every identifier in it belongs to the same unit.", UPLOAD_CORRECTED],
      },
      {
        when: "If a stored identifier is on the wrong unit, for one or a few units",
        steps: [
          "Open {units}, and click the pencil next to the identifier on the unit that has the wrong value.",
          ON_THE_UNIT[1],
          "When two units have each other's values, first remove the value from one unit, then give it to the other: a value is on one unit at a time.",
          RERUN_SAME,
        ],
      },
      {
        when: "If a stored identifier is on the wrong unit, for many units",
        steps: [
          DOWNLOAD_CLASHES,
          `${FILL_IN} When two units have each other's values, correct both lines: they change together (a swap).`,
          CORRECT,
          APPLY,
        ],
      },
    ],
  },
  {
    kind: "Identifier taken",
    meaning: "The new value is already stored on another unit, and this file does not give that unit a new value.",
    decide: "Does the other unit really hold this value, or is your new value wrong?",
    choices: [
      {
        when: "If your new value is wrong",
        steps: ["Correct the value in your file.", UPLOAD_CORRECTED],
      },
      {
        when: "If the other unit's value is wrong too",
        steps: [
          "Add a row for the other unit to your file, with its stored value and its right value, so both change together (a swap).",
          UPLOAD_CORRECTED,
        ],
      },
    ],
  },
];

/** A step's text in pieces, each clicked label marked bold. */
export function helpPieces(text: string, palette: string): { text: string; bold: boolean }[] {
  return text
    .replaceAll("{palette}", palette)
    .split(/(\*\*[^*]+\*\*)/)
    .filter((piece) => piece !== "")
    .map((piece) =>
      piece.startsWith("**") ? { text: piece.slice(2, -2), bold: true } : { text: piece, bold: false }
    );
}

/** A unit an error message names, as analysis writes it: legal unit 'NAME' {"tax_ident": "1", ...}. */
export interface MessageUnit {
  unitType: "legal_unit" | "establishment";
  name: string;
  identifiers: Record<string, string>;
}

/**
 * The units an error message names, in order: each "legal unit 'NAME' {identifiers}" or
 * "establishment 'NAME' {identifiers}" (import.analyse_external_idents writes them so, a name's
 * own quote doubled).
 */
export function unitsInMessage(message: string): MessageUnit[] {
  const units: MessageUnit[] = [];
  for (const m of message.matchAll(/(legal unit|establishment) '((?:[^']|'')*)' (\{[^{}]*\})/g)) {
    try {
      units.push({
        unitType: m[1] === "legal unit" ? "legal_unit" : "establishment",
        name: m[2].replaceAll("''", "'"),
        identifiers: JSON.parse(m[3]) as Record<string, string>,
      });
    } catch {
      // Not an identifier set: not a unit.
    }
  }
  return units;
}

/** The help for an error message, found by the kind it leads with; null when there is none. */
export function issueHelpFor(message: string): IssueHelp | null {
  const kind = /^([^:]{3,60}):/.exec(message)?.[1];
  return ISSUE_HELP.find((h) => h.kind === kind) ?? null;
}

/**
 * The "What now" sheet of an Identifier clashes Excel download: the mindset for filling it in. Each
 * line of the file is a unit a failed row found; the person decides, line by line, which value is
 * wrong, the stored one (fix existing) or the failed file's (fix upload), before anything is changed.
 */
export const IDENTIFIER_CLASH_FILE_GUIDE: readonly string[] = [
  "What now: each line is a unit that a row of the failed job found. A row whose identifiers find two units has two lines.",
  "",
  "For each line, decide which value is right. Use what you know besides the file: the register, the unit's name, address and history.",
  "  failed_row is the row of the failed job.",
  "  fix: choose existing when the stored value is wrong, or upload when the failed file was wrong.",
  "  <code>_existing is the value stored on the unit now.",
  "  <code>_upload is the value the failed file gave.",
  "  <code> starts as the stored value: write the right value here.",
  "  notes: write why. With fix existing, it is kept in the unit's notes with the change.",
  "",
  "fix existing changes the stored identifier. fix upload changes nothing stored: the right value goes into the failed row when the corrections are applied.",
  "When two units have each other's values, keep both lines with fix existing: they change together (a swap).",
  "Delete the lines you do not decide on now.",
  "",
  "Upload the file to a job made with Create job to correct identifiers. When it has finished, click Apply corrections to job … on its page: a new job runs the rows that failed on an identifier again. The failed job stays as it is.",
  "",
  ...ISSUE_HELP.flatMap((h) => [
    h.kind,
    `  ${h.meaning}`,
    `  ${h.decide}`,
    ...h.choices.flatMap((c) => [
      `  ${c.when}:`,
      ...c.steps.map((step, i) => `    ${i + 1}. ${plainStep(step)}`),
    ]),
    "",
  ]),
];

/** A step as plain text, for a sheet: clicked labels in quotes, the palette's keys for both computers. */
function plainStep(step: string): string {
  return helpPieces(step.replaceAll("{units}", "the unit (find it under **Statistical Units**)"), "⌘⇧K on a Mac, Ctrl⇧K elsewhere")
    .map((p) => (p.bold ? `"${p.text}"` : p.text))
    .join("");
}
