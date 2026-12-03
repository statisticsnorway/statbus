import { describeRowInUse } from "./code-list-usage";

describe("describeRowInUse", () => {
  it("names one unit in the singular", () => {
    expect(
      describeRowInUse("Dormant", [{ table_name: "legal_unit", uses: 1 }])
    ).toBe(
      "“Dormant” cannot be deleted: it is used by 1 legal unit. Turn off Enabled to hide it instead."
    );
  });

  it("lists every kind of use with its count", () => {
    expect(
      describeRowInUse("Census", [
        { table_name: "establishment", uses: 2500 },
        { table_name: "import_definition", uses: 1 },
        { table_name: "legal_unit", uses: 3 },
      ])
    ).toBe(
      "“Census” cannot be deleted: it is used by 2,500 establishments, 1 import definition, 3 legal units. Turn off Enabled to hide it instead."
    );
  });
});
