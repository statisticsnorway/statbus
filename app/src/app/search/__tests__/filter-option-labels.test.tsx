/**
 * me90tg, bqqcqd: each /search list filter shows every option with its current name and code, so two
 * rows that share a name are two distinct options. Lists ordered by code (legal form, sector, region,
 * activity category) read "CODE Name"; data source and country read "Name (CODE)". The Country filter
 * lists the installation's own country first. Jest runs in node, so the filters render with renderToStaticMarkup and OptionsFilter is
 * replaced by a list of its option labels.
 */
import { renderToStaticMarkup } from "react-dom/server";
import type { SearchFilterOption } from "../search.d";

const pageData = {
  allDataSources: [
    {
      id: 1,
      code: "CNSS2016",
      name: "Caisse Nationale de la Sécurité Sociale",
    },
    {
      id: 2,
      code: "CNSS2017",
      name: "Caisse Nationale de la Sécurité Sociale",
    },
  ],
  allLegalForms: [
    { id: 1, code: "AS", name: "Aksjeselskap" },
    { id: 2, code: "ASA", name: "Aksjeselskap" },
  ],
  allSectors: [
    { id: 1, path: "1", label: "1", code: "1", name: "Sector" },
    { id: 2, path: "2", label: "2", code: "2", name: "Sector" },
  ],
  allRegions: [
    { id: 1, path: "01", level: 1, label: "01", code: "01", name: "Region" },
    { id: 2, path: "02", level: 1, label: "02", code: "02", name: "Region" },
  ],
  allActivityCategories: [
    {
      standard_code: "nace_v2.1",
      id: 1,
      path: "A",
      parent_path: null,
      code: "A",
      label: "A",
      name: "Farming",
      description: null,
    },
    {
      standard_code: "nace_v2.1",
      id: 2,
      path: "B",
      parent_path: null,
      code: "B",
      label: "B",
      name: "Farming",
      description: null,
    },
  ],
  allCountries: [
    { id: 10, iso_2: "AL", name: "Albania" },
    { id: 20, iso_2: "MA", name: "Morocco" },
    { id: 30, iso_2: "NO", name: "Norway" },
  ],
  domesticCountryId: 20,
};

jest.mock("@/atoms/search", () => ({
  useSearchPageData: () => pageData,
  useSearchFilters: () => ({ filters: {}, updateFilters: () => {} }),
}));

jest.mock("@/app/search/components/options-filter", () => ({
  OptionsFilter: ({
    title,
    options,
  }: {
    title: string;
    options: SearchFilterOption[];
  }) => (
    <ul title={title}>
      {options.map((o) => (
        <li key={`${o.value}`}>{o.label}</li>
      ))}
    </ul>
  ),
}));

import DataSourceFilter from "../filters/data-source/data-source-filter";
import LegalFormFilter from "../filters/legal-form/legal-form-filter";
import SectorFilter from "../filters/sector/sector-filter";
import RegionFilter from "../filters/region/region-filter";
import ActivityCategoryFilter from "../filters/activity-category/activity-category-filter";
import CountryFilter from "../filters/country-filter";

const labels = (html: string) =>
  [...html.matchAll(/<li>([^<]*)<\/li>/g)].map((m) =>
    m[1].replace(/&#x27;/g, "'")
  );

describe("search list filters lead each option with what the list is ordered by", () => {
  it.each([
    [
      "Data source",
      <DataSourceFilter key="ds" />,
      [
        "Caisse Nationale de la Sécurité Sociale (CNSS2016)",
        "Caisse Nationale de la Sécurité Sociale (CNSS2017)",
      ],
    ],
    [
      "Legal form",
      <LegalFormFilter key="lf" />,
      ["AS Aksjeselskap", "ASA Aksjeselskap"],
    ],
    ["Sector", <SectorFilter key="s" />, ["1 Sector", "2 Sector"]],
    ["Region", <RegionFilter key="r" />, ["Missing", "01 Region", "02 Region"]],
    [
      "Activity category",
      <ActivityCategoryFilter key="a" />,
      ["Missing", "A Farming", "B Farming"],
    ],
  ])(
    "%s: two rows with one name are two options",
    (_title, element, expected) => {
      expect(labels(renderToStaticMarkup(element))).toEqual(expected);
    }
  );

  it("Country lists the installation's own country first, then by name", () => {
    expect(labels(renderToStaticMarkup(<CountryFilter />))).toEqual([
      "Morocco (MA)",
      "Albania (AL)",
      "Norway (NO)",
    ]);
  });
});
