import { missingRegionNote } from "./missing-region-codes";

// 5necw2: beside "No region", the note names the codes the region list stores as no region.
describe("missingRegionNote", () => {
  it("names codes that share a name once", () => {
    expect(
      missingRegionNote([
        { code: "99", name: "Uoppgitt" },
        { code: "9999", name: "Uoppgitt" },
      ])
    ).toBe("Codes 99 and 9999 (Uoppgitt) are stored as no region.");
  });

  it("names each code with its own name when the names differ", () => {
    expect(
      missingRegionNote([
        { code: "00", name: "Not stated" },
        { code: "98", name: "Unknown" },
        { code: "99", name: "Other" },
      ])
    ).toBe(
      "Codes 00 (Not stated), 98 (Unknown) and 99 (Other) are stored as no region."
    );
  });

  it("says one code in the singular, and nothing without one", () => {
    expect(missingRegionNote([{ code: "99", name: "Uoppgitt" }])).toBe(
      "Code 99 (Uoppgitt) is stored as no region."
    );
    expect(missingRegionNote([])).toBeNull();
  });
});
