import ExcelJS from "@protobi/exceljs";
import { strFromU8, unzipSync } from "fflate";
import {
  buildRegionsWorkbook,
  regionsExcelBytes,
  REGION_KINDS,
} from "./regions-excel";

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

  // Owner 2026-12-17: "Longyearbyen arealplanområde" showed as "Longyearby" in Excel.
  it("makes each column wide enough for its longest cell", async () => {
    const workbook = await buildRegionsWorkbook(csv);
    const sheet = workbook.getWorksheet("Regions")!;
    expect(sheet.getColumn(2).width).toBeGreaterThanOrEqual(
      "Sokkelen, uspesifisert".length
    );
    expect(sheet.getColumn(1).width).toBeGreaterThanOrEqual("23.99".length);
    expect(sheet.getColumn(6).width).toBeGreaterThanOrEqual("auxiliary".length);
  });
});

// Codes such as 03 and 11.06 are text on purpose, so they keep their form when the file comes back.
// The file says so (ignoredErrors numberStoredAsText and twoDigitTextYear), so Excel does not flag
// every code cell, neither as a number stored as text (03) nor as a text date (11.19 reads as month.year).
describe("regionsExcelBytes", () => {
  it("tells Excel the region cells are text on purpose, and stays a workbook Excel opens", async () => {
    const csv = "path,name,kind\n03,Oslo,regular\n11.06,Haugesund,regular\n";
    const bytes = await regionsExcelBytes(csv);
    const sheetXml = strFromU8(unzipSync(bytes)["xl/worksheets/sheet1.xml"]);
    expect(sheetXml).toContain(
      '<ignoredErrors><ignoredError sqref="A1:C1003" numberStoredAsText="1" twoDigitTextYear="1"/></ignoredErrors>'
    );
    // Schema order: ignoredErrors comes after dataValidations and the page setup, last before </worksheet> here.
    expect(sheetXml.indexOf("<ignoredErrors>")).toBeGreaterThan(
      sheetXml.indexOf("</dataValidations>")
    );
    expect(sheetXml.indexOf("<ignoredErrors>")).toBeGreaterThan(
      sheetXml.indexOf("<pageMargins")
    );

    const loaded = new ExcelJS.Workbook();
    await loaded.xlsx.load(
      bytes.buffer.slice(
        bytes.byteOffset,
        bytes.byteOffset + bytes.byteLength
      ) as ArrayBuffer
    );
    const sheet = loaded.getWorksheet("Regions")!;
    expect(sheet.getCell("A3").value).toBe("11.06");
    expect(sheet.getCell("C2").dataValidation).toMatchObject({ type: "list" });
  });
});
