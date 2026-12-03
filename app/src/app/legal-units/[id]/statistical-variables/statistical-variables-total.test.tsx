/**
 * batabk, 3m95em: a unit's Statistical variables page shows under each own value its Σ total, the line
 * the Links tree shows: "Σ 728 = 700 + 28" for a legal unit's sum variable, "Σ 11 = max(11, 11)" when
 * max applies, with the ⓘ; an enterprise's "Σ 728".
 * The legal unit form and the enterprise form render with renderToStaticMarkup (Jest runs in node),
 * their data hooks given by the test.
 */
import { renderToStaticMarkup } from "react-dom/server";

const statDefinitions = [
  {
    id: 1,
    code: "employees",
    name: "Employees",
    type: "int",
    lu_es_rollup: "max",
  },
  {
    id: 2,
    code: "turnover",
    name: "Turnover",
    type: "int",
    lu_es_rollup: "sum",
  },
];
jest.mock("@/atoms/base-data", () => ({
  useBaseData: () => ({ statDefinitions }),
}));
jest.mock("@/atoms/auth", () => ({
  usePermission: () => ({ canAccessAdminTools: false }),
}));
jest.mock("@/hooks/use-client-ready", () => ({ useClientReady: () => true }));
jest.mock(
  "@/components/statistical-unit-details/use-unit-quality-marks",
  () => ({
    useUnitQualityMarks: () => new Map(),
  })
);
jest.mock("@/components/statistical-unit-details/quality-mark", () => ({
  QualityMark: () => null,
}));
jest.mock("@/components/form/editable-field-with-metadata", () => ({
  EditableFieldWithMetadata: ({
    label,
    value,
  }: {
    label: string;
    value: unknown;
  }) => <div data-field={label}>{String(value)}</div>,
}));
jest.mock("../update-legal-unit-server-actions", () => ({
  updateStatisticalVariables: () => null,
}));

const es = (employees: number, turnover: number) => ({
  status: { used_for_counting: true },
  stat_for_unit: [
    { stat_definition_id: 1, value_int: employees },
    { stat_definition_id: 2, value_int: turnover },
  ],
});
jest.mock("@/components/statistical-unit-details/use-unit-details", () => ({
  useStatisticalUnitDetails: () => ({
    data: {
      legal_unit: [
        {
          id: 7,
          stat_for_unit: [
            { stat_definition_id: 1, value_int: 11 },
            { stat_definition_id: 2, value_int: 700 },
          ],
        },
      ],
    },
    isLoading: false,
    error: null,
    revalidate: () => {},
  }),
  useStatisticalUnitStats: () => ({
    data: { stats_summary: { employees: { sum: 11 }, turnover: { sum: 728 } } },
    isLoading: false,
    error: null,
  }),
  useStatisticalUnitHierarchy: () => ({
    hierarchy: {
      enterprise: {
        legal_unit: [{ id: 7, establishment: [es(5, 20), es(6, 8)] }],
      },
    },
    isLoading: false,
    error: null,
  }),
}));

import LegalUnitForm from "./statistical-variables-form";
import EnterpriseForm from "@/app/enterprises/[id]/statistical-variables/statistical-variables-form";

const text = (html: string) =>
  html.replace(/<[^>]+>/g, "").replace(/\s+/g, " ");

describe("a legal unit's Statistical variables", () => {
  const html = renderToStaticMarkup(<LegalUnitForm id="7" />);
  it("shows Σ with max(own, establishments) under a max variable", () => {
    expect(text(html)).toContain("Σ11= max(11, 11)");
  });
  it("shows Σ = own + establishments under a sum variable", () => {
    expect(text(html)).toContain("Σ728= 700 + 28");
  });
  it("has the ⓘ for each total", () => {
    expect(
      html.match(/How this (Employees|Turnover) total is made/g)
    ).toHaveLength(2);
  });
});

describe("an enterprise's Statistical variables", () => {
  const html = renderToStaticMarkup(<EnterpriseForm id="7" />);
  it("shows each variable's Σ with the enterprise's ⓘ", () => {
    expect(text(html)).toContain("Σ11");
    expect(text(html)).toContain("Σ728");
    expect(
      html.match(/How this (Employees|Turnover) total is made/g)
    ).toHaveLength(2);
  });
});
