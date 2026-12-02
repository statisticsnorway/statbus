// afs5jm: the column groups and presets name the export's columns; the server keeps their order.
import { exportColumns } from "./export-sql";
import { EXPORT_COLUMN_GROUPS, EXPORT_PRESETS, columnsOfGroups, type ExportColumnGroupKey } from "./export-columns";

const codes = { externalIdentCodes: ["tax_ident", "stat_ident"], statCodes: ["employees", "turnover"] };
const all = exportColumns(codes, new URLSearchParams()).map((c) => c.name);
const download = (columns: string[]) =>
  exportColumns(codes, new URLSearchParams({ columns: columns.join(",") })).map((c) => c.name);

describe("export column groups (afs5jm)", () => {
  it("hold every export column exactly once, in export order", () => {
    const grouped = EXPORT_COLUMN_GROUPS.flatMap((group) => group.columns(codes));
    expect(grouped).toHaveLength(new Set(grouped).size);
    expect([...grouped].sort()).toEqual([...all].sort());
    expect(download(grouped)).toEqual(all);
  });

  it("all groups ticked download every column", () => {
    const every = new Set<ExportColumnGroupKey>(EXPORT_COLUMN_GROUPS.map((group) => group.key));
    expect(download(columnsOfGroups(every, codes))).toEqual(all);
  });
});

describe("download presets (afs5jm)", () => {
  it("All columns is the first, the default, and asks for no columns= at all", () => {
    expect(EXPORT_PRESETS[0]).toMatchObject({ key: "all", label: "All columns", columns: null });
  });

  it("each other preset starts with the identifiers, name, unit type and period, in export order", () => {
    for (const preset of EXPORT_PRESETS.slice(1)) {
      const names = download(preset.columns!(codes));
      expect(names.slice(0, 5)).toEqual(["tax_ident", "stat_ident", "valid_from", "valid_to", "name"]);
      expect(names).toContain("unit_type");
    }
  });

  it("gives what its name says", () => {
    const columnsOf = (key: string) => download(EXPORT_PRESETS.find((p) => p.key === key)!.columns!(codes));
    expect(columnsOf("identification")).toEqual(["tax_ident", "stat_ident", "valid_from", "valid_to", "name", "unit_type"]);
    expect(columnsOf("address")).toContain("physical_postcode");
    expect(columnsOf("address")).toContain("postal_country_iso_2");
    expect(columnsOf("contact")).toContain("email_address");
    expect(columnsOf("classification")).toEqual(expect.arrayContaining(["primary_activity_category_code", "sector_code", "status_code"]));
    expect(columnsOf("statistics").slice(-2)).toEqual(["employees", "turnover"]);
  });
});

describe("import columns in the download (t0fefx)", () => {
  it("All columns gives data_source_code, postal_region_code and tag_path", () => {
    expect(all).toEqual(expect.arrayContaining(["data_source_code", "postal_region_code", "tag_path"]));
    expect(all.indexOf("postal_region_code")).toBe(all.indexOf("postal_postplace") + 1);
  });

  it("the dialog's groups hold them: postal region in Postal address, data source and tags in their own", () => {
    const groupOf = (key: ExportColumnGroupKey) => EXPORT_COLUMN_GROUPS.find((g) => g.key === key)!.columns(codes);
    expect(groupOf("postal_address")).toContain("postal_region_code");
    expect(groupOf("data_source")).toEqual(["data_source_code"]);
    expect(groupOf("tags")).toEqual(["tag_path"]);
  });

  it("several data sources or tags are one comma-separated cell", () => {
    const sql = (name: string) => exportColumns(codes, new URLSearchParams()).find((c) => c.name === name)!.sql;
    expect(sql("data_source_code")).toBe(`array_to_string(su."data_source_codes", ',')`);
    expect(sql("tag_path")).toBe(`array_to_string(su."tag_paths", ',')`);
    expect(sql("postal_region_code")).toBe(`su."postal_region_code"`);
  });
});
