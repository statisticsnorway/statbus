/**
 * f51dxt: on /search each identifier type offered for filtering shows its
 * code after its name, in the Identifiers popover (labels, placeholders,
 * hierarchical inputs) and in the table header. Jest runs in node, so the
 * components render with renderToStaticMarkup.
 */
import { renderToStaticMarkup } from "react-dom/server";
import type { Tables } from "@/lib/database.types";

jest.mock("@/atoms/search", () => ({
  useSearchFilters: () => ({ filters: {}, updateFilters: () => {} }),
}));

import { ExternalIdentInputs } from "../filters/external-ident/external-ident-inputs";

const types = [
  { code: "tax_ident", name: "Tax Identifier", shape: "regular", labels: null },
  {
    code: "stat_ident",
    name: "Statistical Identifier",
    shape: "regular",
    labels: null,
  },
  {
    code: "census_ident",
    name: "Census Identifier",
    shape: "hierarchical",
    labels: "census.region",
  },
] as unknown as Tables<"external_ident_type_ordered">[];

describe("identifier filter shows each type's code", () => {
  const html = renderToStaticMarkup(
    <ExternalIdentInputs externalIdentTypes={types} />
  );

  it.each([
    ["Tax Identifier", "tax_ident"],
    ["Statistical Identifier", "stat_ident"],
    ["Census Identifier", "census_ident"],
  ])("label %s is followed by its code %s in grey", (name, code) => {
    expect(html).toContain(
      `${name}<span class="ml-1 text-xs font-normal text-gray-500">${code}</span>`
    );
  });

  it("placeholders name the type and its code", () => {
    expect(html).toContain(
      'placeholder="Search by Tax Identifier (tax_ident)"'
    );
    expect(html).toContain(
      'placeholder="Search by Statistical Identifier (stat_ident)"'
    );
  });
});
