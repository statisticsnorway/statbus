/**
 * Words for what public.code_list_row_usage reports: per referencing table,
 * the number of distinct units (or other records) that use a code-list row.
 */
const nouns: Record<string, [string, string]> = {
  legal_unit: ["legal unit", "legal units"],
  establishment: ["establishment", "establishments"],
  enterprise: ["enterprise", "enterprises"],
  power_group: ["power group", "power groups"],
  contact: ["contact", "contacts"],
  person_for_unit: ["person link", "person links"],
  import_definition: ["import definition", "import definitions"],
};

export interface RowUsage {
  readonly table_name: string;
  readonly uses: number;
}

/** The message that refuses to delete a custom row still in use. */
export function describeRowInUse(
  name: string,
  usage: ReadonlyArray<RowUsage>
): string {
  const parts = usage
    .filter((u) => u.uses > 0)
    .map((u) => {
      const [one, many] = nouns[u.table_name] ?? [
        `${u.table_name} row`,
        `${u.table_name} rows`,
      ];
      return `${u.uses.toLocaleString("en")} ${u.uses === 1 ? one : many}`;
    });
  const usedBy = parts.length > 0 ? parts.join(", ") : "other records";
  return `“${name}” cannot be deleted: it is used by ${usedBy}. Turn off Enabled to hide it instead.`;
}
