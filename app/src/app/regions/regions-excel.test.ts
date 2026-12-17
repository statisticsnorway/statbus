import ExcelJS from "@protobi/exceljs";
import { buildRegionsWorkbook, REGION_KINDS } from "./regions-excel";

// 5necw2: the regions download is the upload file. Its kind column offers the three kinds
// (public.region_kind) as a dropdown, so a person sets a code's kind without typing it.
describe("buildRegionsWorkbook", () => {
  const csv =
    'path,name,latitude,longitude,altitude,kind\n03,Oslo,59.9,10.7,,regular\n23.99,"Sokkelen, uspesifisert",,,,auxiliary\n99,Uoppgitt,,,,missing\n';

  it("keeps every cell as text and offers the kinds as a list on the kind column", async () => {
    const workbook = await buildRegionsWorkbook(csv);
    const bytes = await workbook.xlsx.writeBuffer();
    const loaded = new ExcelJS.Workbook();
    await loaded.xlsx.load(bytes as ArrayBuffer);
    const sheet = loaded.getWorksheet("Regions");
    if (!sheet) throw new Error("Regions worksheet was not written");

    expect(sheet.getRow(1).values).toEqual([
      undefined,
      "path",
      "name",
      "latitude",
      "longitude",
      "altitude",
      "kind",
    ]);
    expect(sheet.getRow(2).getCell(1).value).toBe("03");
    expect(sheet.getRow(3).getCell(2).value).toBe("Sokkelen, uspesifisert");
    expect(sheet.getRow(4).getCell(6).value).toBe("missing");

    // A row a person adds below the regions gets the list too.
    for (const address of ["F2", "F4", "F500"]) {
      const validation = sheet.getCell(address).dataValidation;
      expect(validation).toMatchObject({
        type: "list",
        allowBlank: true,
        formulae: [`"${REGION_KINDS.join(",")}"`],
        showErrorMessage: true,
      });
    }
    expect(sheet.getCell("E2").dataValidation).toBeFalsy();
  });

  it("puts no list on a file without a kind column", async () => {
    const workbook = await buildRegionsWorkbook("path,name\n03,Oslo\n");
    const bytes = await workbook.xlsx.writeBuffer();
    const loaded = new ExcelJS.Workbook();
    await loaded.xlsx.load(bytes as ArrayBuffer);
    const sheet = loaded.getWorksheet("Regions")!;
    expect(sheet.getCell("B2").dataValidation).toBeFalsy();
    expect(sheet.getCell("C2").dataValidation).toBeFalsy();
  });
});
