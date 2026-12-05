import { helpPieces, issueHelpFor, unitsInMessage } from "@/lib/import-issue-help";

describe("issueHelpFor", () => {
  it("finds the help by the kind the message leads with", () => {
    const help = issueHelpFor(
      `Identifier mismatch: the file's identifiers {"tax_ident": "1"} find, by stat_ident 'S', legal unit 'A' {"tax_ident": "2"}, whose tax_ident is '2', not '1'`
    );
    expect(help?.kind).toBe("Identifier mismatch");
    expect(help?.choices.map((c) => c.when)).toEqual([
      "If the file is wrong",
      "If the stored value is wrong, for one or a few units",
      "If there are many rows, whichever is wrong",
    ]);
  });

  it("offers a conflict no mismatch file: its rows are about two units", () => {
    expect(issueHelpFor("Identifier conflict: the file's identifiers ...")?.choices.map((c) => c.when)).toEqual([
      "If the file mixes two units' identifiers",
      "If a stored identifier is on the wrong unit, for one or a few units",
    ]);
  });

  it("gives help for a conflict and a taken identifier", () => {
    expect(issueHelpFor("Identifier conflict: the file's identifiers ...")?.kind).toBe("Identifier conflict");
    expect(issueHelpFor("Identifier taken: the file's identifiers ...")?.kind).toBe("Identifier taken");
  });

  it("gives none for a message of another kind", () => {
    expect(issueHelpFor("Note missing: write why the identifier changes")).toBeNull();
  });
});

describe("helpPieces", () => {
  it("marks each clicked label bold and fills in the palette's keys", () => {
    expect(helpPieces("Open the command palette (**{palette}**), choose **Clone settings…**.", "⌘⇧K")).toEqual([
      { text: "Open the command palette (", bold: false },
      { text: "⌘⇧K", bold: true },
      { text: "), choose ", bold: false },
      { text: "Clone settings…", bold: true },
      { text: ".", bold: false },
    ]);
  });
});

describe("unitsInMessage", () => {
  it("finds each unit an Identifier conflict names, with its identifiers", () => {
    expect(
      unitsInMessage(
        `Identifier conflict: the file's identifiers {"tax_ident": "9", "stat_ident": "S-B"} find different legal units: by tax_ident '9' legal unit 'ALFA AS' {"tax_ident": "9", "stat_ident": "S-A"}; by stat_ident 'S-B' legal unit 'O''BRIEN AS' {"tax_ident": "1", "stat_ident": "S-B"}`
      )
    ).toEqual([
      { unitType: "legal_unit", name: "ALFA AS", identifiers: { tax_ident: "9", stat_ident: "S-A" } },
      { unitType: "legal_unit", name: "O'BRIEN AS", identifiers: { tax_ident: "1", stat_ident: "S-B" } },
    ]);
  });
});
