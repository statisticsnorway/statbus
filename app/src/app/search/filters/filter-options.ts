import type { Tables } from "@/lib/database.types";
import { countryOptions } from "@/components/form/country-options";
import type { SearchFilterOption } from "../search.d";

/**
 * How an option label leads: with what its list is ordered by. Lists ordered by code (activity
 * categories, legal forms, regions, sectors) read "CODE Name", so the eye scans the codes; the others
 * (data sources, countries) read "Name (CODE)" (bqqcqd).
 */
export type FilterOptionLabelForm = "code_first" | "name_first";

/**
 * A search filter option's label: the row's current name and its code, in the list's form. Two rows
 * that share a name stay two distinct options (me90tg). A row without a code shows its name; one
 * without a name shows its code.
 */
export function filterOptionLabel(
  name: string | null | undefined,
  code: string | null | undefined,
  form: FilterOptionLabelForm
): string {
  if (name && code)
    return form === "code_first" ? `${code} ${name}` : `${name} (${code})`;
  return name || code || "";
}

const option = (
  name: string | null,
  code: string | null,
  value: string,
  form: FilterOptionLabelForm
): SearchFilterOption => {
  const label = filterOptionLabel(name, code, form);
  return { label, value, humanReadableValue: label };
};

/** Data sources units use; the filter's value is the code. */
export function dataSourceFilterOptions(
  rows: readonly Tables<"data_source_used">[]
): SearchFilterOption[] {
  return rows
    .filter((r) => r.code != null)
    .map((r) => option(r.name, r.code, r.code!, "name_first"));
}

/** Legal forms units use; the filter's value is the code. */
export function legalFormFilterOptions(
  rows: readonly Tables<"legal_form_used">[]
): SearchFilterOption[] {
  return rows
    .filter((r) => r.code != null)
    .map((r) => option(r.name, r.code, r.code!, "code_first"));
}

/** Sectors units use (with their ancestors); the filter's value is the path. */
export function sectorFilterOptions(
  rows: readonly Tables<"sector_used">[]
): SearchFilterOption[] {
  return rows
    .filter((r) => r.path != null)
    .map((r) => option(r.name, r.code, String(r.path), "code_first"));
}

/** Regions units use (with their ancestors); the filter's value is the path. */
export function regionFilterOptions(
  rows: readonly Tables<"region_used">[]
): SearchFilterOption[] {
  return rows
    .filter((r) => r.path != null)
    .map((r) => option(r.name, r.code, String(r.path), "code_first"));
}

/** Activity categories units use (with their ancestors); the filter's value is the path. */
export function activityCategoryFilterOptions(
  rows: readonly Tables<"activity_category_used">[]
): SearchFilterOption[] {
  return rows
    .filter((r) => r.path != null)
    .map((r) => option(r.name, r.code, String(r.path), "code_first"));
}

/**
 * Countries units are located in; the filter's value is the id. The installation's own country first,
 * then by name, as the location forms list them (countryOptions).
 */
export function countryFilterOptions(
  rows: readonly Tables<"country_used">[],
  domesticCountryId: number | null | undefined
): SearchFilterOption[] {
  const byId = new Map(rows.map((r) => [r.id, r]));
  return countryOptions(rows, domesticCountryId).map(({ value }) => {
    const row = byId.get(value)!;
    return option(row.name, row.iso_2, String(value), "name_first");
  });
}
