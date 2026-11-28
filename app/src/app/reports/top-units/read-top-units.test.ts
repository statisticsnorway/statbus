import { fetchWithAuthRefresh } from "@/context/RestClientStore";
import { readTopUnits, TOP_UNITS } from "./read-top-units";
import { readTopUnitsUrl, topUnitsRestFilters } from "./top-units-url";

jest.mock("@/context/RestClientStore", () => ({
  fetchWithAuthRefresh: jest.fn(),
}));
const fetchMock = fetchWithAuthRefresh as jest.MockedFunction<typeof fetchWithAuthRefresh>;

// ppvxg2 (tests first written by buffalo for the Drilldown's Units panel, moved here with it):
// Top Units reads its units in Search's order (the jsonb sum, then unit_type, unit_id), the order
// admin.generate_statistical_unit_jsonb_indices builds an index for.
const units = [
  { unit_type: "enterprise", unit_id: 7, name: "Equinor", stats_summary: { employees: { sum: 21000, count: 1 } } },
];

/** The query of the one URL readTopUnits asked for, as a list of [name, value] in order. */
async function askedFor(...args: Parameters<typeof readTopUnits>) {
  fetchMock.mockReset();
  fetchMock.mockResolvedValue(new Response(JSON.stringify(units), { status: 200 }));
  const read = await readTopUnits(...args);
  expect(fetchMock).toHaveBeenCalledTimes(1);
  const [path, query] = String(fetchMock.mock.calls[0][0]).split("?");
  return { read, path, query: [...new URLSearchParams(query)] };
}

const filtersOf = (query: string) => topUnitsRestFilters(readTopUnitsUrl(new URLSearchParams(query)));

describe("readTopUnits", () => {
  it("reads the largest reporting units of the whole country by the variable's sum, then unit type and id", async () => {
    expect(await askedFor(filtersOf("unit_type=enterprise"), "2026-11-28", "employees", "desc")).toEqual({
      read: units,
      path: "/rest/statistical_unit",
      query: [
        ["select", "unit_type,unit_id,name,stats_summary"],
        ["unit_type", "eq.enterprise"],
        ["stats_summary->employees->sum", "not.is.null"],
        ["existence_from", "lte.2026-11-28"],
        ["existence_until", "gt.2026-11-28"],
        ["order", "stats_summary->employees->sum.desc.nullslast,unit_type.asc,unit_id.asc"],
        ["limit", String(TOP_UNITS)],
      ],
    });
    expect(TOP_UNITS).toBe(15);
  });

  it("reads the smallest reporting units within every filter, as Search sends them", async () => {
    const { query } = await askedFor(
      filtersOf(
        "unit_type=establishment&physical_region_path=03.01&primary_activity_category_path=L.68&sector_path=2100&legal_form_code=AS,ASA&status_code=active&physical_country=215"
      ),
      "2026-11-28",
      "employees",
      "asc"
    );
    expect(query).toEqual([
      ["select", "unit_type,unit_id,name,stats_summary"],
      ["unit_type", "eq.establishment"],
      ["physical_region_path", "cd.03.01"],
      ["primary_activity_category_path", "cd.L.68"],
      ["sector_path", "cd.2100"],
      ["legal_form_code", "in.(AS,ASA)"],
      ["status_code", "in.(active)"],
      ["physical_country_id", "in.(215)"],
      ["stats_summary->employees->sum", "not.is.null"],
      ["existence_from", "lte.2026-11-28"],
      ["existence_until", "gt.2026-11-28"],
      ["order", "stats_summary->employees->sum.asc,unit_type.asc,unit_id.asc"],
      ["limit", "15"],
    ]);
  });

  it("fails with the server's status and message when the read is refused", async () => {
    fetchMock.mockReset();
    fetchMock.mockResolvedValue(new Response("permission denied for table statistical_unit", { status: 403 }));
    await expect(readTopUnits(filtersOf(""), "2026-11-28", "employees", "desc")).rejects.toThrow(
      "403 permission denied for table statistical_unit"
    );
  });
});
