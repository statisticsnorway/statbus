// 8p81cc: every import job links to the upload page of its import step; a Unit Update job (mode
// generic_unit) to the Update Units upload page.
import { getUploadPath } from "./import-mode-paths";

describe("the upload page of an import job", () => {
  it("is its import step's upload page", () => {
    expect(getUploadPath("legal_unit", "j1")).toBe("/import/legal-units/upload/j1");
    expect(getUploadPath("establishment_formal", "j2")).toBe("/import/establishments/upload/j2");
    expect(getUploadPath("establishment_informal", "j3")).toBe("/import/establishments-without-legal-unit/upload/j3");
    expect(getUploadPath("generic_unit", "j4")).toBe("/import/unit-updates/upload/j4");
    expect(getUploadPath("legal_relationship", "j5")).toBe("/import/upload/j5");
  });
});
