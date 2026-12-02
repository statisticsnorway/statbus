/**
 * The export's column groups and download presets (afs5jm). Shared by the browser (the Download menu
 * and the Customize columns dialog) and the server (exportColumns, which keeps the one export
 * order): a group names the columns it holds, so a preset or a custom choice is a list of names the
 * server filters its ordered list by. Installation-specific columns (identifier types, statistical
 * variables) are given by the caller.
 */

/** The installation's configured columns, in display order. */
export interface ExportColumnCodes {
  /** Enabled external identifier type codes. */
  externalIdentCodes: ReadonlyArray<string>;
  /** Enabled statistical variable codes. */
  statCodes: ReadonlyArray<string>;
}

/** A group of export columns, as the Customize columns dialog shows it. */
export interface ExportColumnGroup {
  key: ExportColumnGroupKey;
  label: string;
  /** The group's columns; an identifier and statistics group's come from the installation. */
  columns: (codes: ExportColumnCodes) => string[];
}

export type ExportColumnGroupKey =
  | "identifiers"
  | "dates_and_name"
  | "activity"
  | "sector_and_legal_form"
  | "physical_address"
  | "coordinates"
  | "postal_address"
  | "contact"
  | "status_and_size"
  | "data_source"
  | "tags"
  | "statistics";

/** The groups, in export order. Every export column is in exactly one. */
export const EXPORT_COLUMN_GROUPS: readonly ExportColumnGroup[] = [
  { key: "identifiers", label: "Identifiers", columns: (codes) => [...codes.externalIdentCodes] },
  {
    key: "dates_and_name",
    label: "Dates and name",
    columns: () => ["valid_from", "valid_to", "name", "unit_type", "birth_date", "death_date"],
  },
  {
    key: "activity",
    label: "Activity",
    columns: () => [
      "primary_activity_category_code",
      "primary_activity_category_name",
      "secondary_activity_category_code",
      "secondary_activity_category_name",
    ],
  },
  { key: "sector_and_legal_form", label: "Sector and legal form", columns: () => ["sector_code", "legal_form_code"] },
  {
    key: "physical_address",
    label: "Physical address",
    columns: () => [
      "physical_address_part1",
      "physical_address_part2",
      "physical_address_part3",
      "physical_postcode",
      "physical_postplace",
      "physical_region_code",
      "physical_region_name",
      "physical_country_iso_2",
    ],
  },
  { key: "coordinates", label: "Coordinates", columns: () => ["latitude", "longitude", "altitude"] },
  {
    key: "postal_address",
    label: "Postal address",
    columns: () => [
      "postal_address_part1",
      "postal_address_part2",
      "postal_address_part3",
      "postal_postcode",
      "postal_postplace",
      "postal_region_code",
      "postal_country_iso_2",
    ],
  },
  {
    key: "contact",
    label: "Contact",
    columns: () => ["web_address", "email_address", "phone_number", "landline", "mobile_number", "fax_number"],
  },
  { key: "status_and_size", label: "Status and size", columns: () => ["status_code", "unit_size_code"] },
  { key: "data_source", label: "Data source", columns: () => ["data_source_code"] },
  { key: "tags", label: "Tags", columns: () => ["tag_path"] },
  { key: "statistics", label: "Statistics", columns: (codes) => [...codes.statCodes] },
];

/**
 * The columns every preset starts with, so a file can be matched back to its units: the
 * identifiers, name, unit_type and the period.
 */
const IDENTIFICATION = (codes: ExportColumnCodes): string[] => [
  ...codes.externalIdentCodes,
  "name",
  "unit_type",
  "valid_from",
  "valid_to",
];

/** A Download menu preset: one click downloads its columns. */
export interface ExportPreset {
  key: string;
  label: string;
  /** Its columns; null is every column (today's file). */
  columns: ((codes: ExportColumnCodes) => string[]) | null;
}

const groupColumns = (key: ExportColumnGroupKey, codes: ExportColumnCodes): string[] =>
  EXPORT_COLUMN_GROUPS.find((group) => group.key === key)!.columns(codes);

/** The presets, as agreed with the owner 2026-11-29 23:21: All columns first, the default. */
export const EXPORT_PRESETS: readonly ExportPreset[] = [
  { key: "all", label: "All columns", columns: null },
  { key: "identification", label: "Identification", columns: IDENTIFICATION },
  {
    key: "address",
    label: "Address",
    columns: (codes) => [
      ...IDENTIFICATION(codes),
      ...groupColumns("physical_address", codes),
      ...groupColumns("postal_address", codes),
    ],
  },
  {
    key: "contact",
    label: "Contact",
    columns: (codes) => [...IDENTIFICATION(codes), ...groupColumns("contact", codes)],
  },
  {
    key: "classification",
    label: "Classification",
    columns: (codes) => [
      ...IDENTIFICATION(codes),
      ...groupColumns("activity", codes),
      ...groupColumns("sector_and_legal_form", codes),
      ...groupColumns("status_and_size", codes),
    ],
  },
  {
    key: "statistics",
    label: "Statistics",
    columns: (codes) => [...IDENTIFICATION(codes), ...groupColumns("statistics", codes)],
  },
];

/**
 * The columns= value for a choice of columns; null for every column, so the request is today's. A
 * column this download's unit type has not is left out by the server (exportColumns).
 */
export function columnsParam(columns: string[] | null): string | null {
  if (columns === null) return null;
  return [...new Set(columns)].join(",");
}

/** The columns of the chosen groups, in export order. */
export function columnsOfGroups(groups: ReadonlySet<ExportColumnGroupKey>, codes: ExportColumnCodes): string[] {
  return EXPORT_COLUMN_GROUPS.filter((group) => groups.has(group.key)).flatMap((group) => group.columns(codes));
}
