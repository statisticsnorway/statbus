import { helpPieces, issueHelpFor } from "@/lib/import-issue-help";

describe("issueHelpFor", () => {
  it("finds the help by the kind the message leads with", () => {
    const help = issueHelpFor(
      `Identifier mismatch: the file's identifiers {"tax_ident": "1"} find, by stat_ident 'S', legal unit 'A' {"tax_ident": "2"}, whose tax_ident is '2', not '1'`
    );
    expect(help?.kind).toBe("Identifier mismatch");
    expect(help?.choices.map((c) => c.when)).toEqual(["If the file is wrong", "If the stored value is wrong"]);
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
