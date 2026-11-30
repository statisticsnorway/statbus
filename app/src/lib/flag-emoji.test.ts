import { flagImage } from "./flag-emoji";

// p9xte6, owner 2026-11-29 14:16: every country's flag is an SVG in public/flags, the made-up KK
// (Northern Cyprus) included, so no system shows two boxed letters.
describe("flagImage", () => {
  it("names the SVG of a country's two-letter code, made-up codes included", () => {
    expect([flagImage("NO"), flagImage("mz"), flagImage("KK")]).toEqual(["/flags/no.svg", "/flags/mz.svg", "/flags/kk.svg"]);
  });

  it("gives no flag without a two-letter code", () => {
    expect([flagImage(null), flagImage(""), flagImage("NOR"), flagImage("1A")]).toEqual([null, null, null, null]);
  });
});
