"use server";
import { getServerRestClient } from "@/context/RestClientStore";
import { zfd } from "zod-form-data";
import { describeInvalidForm } from "@/components/form/metadata-validation";

/**
 * Writes shared by the admin code-list editors (unit sizes, data sources,
 * statuses). Their tables carry admin.shipped_row_guard (migration
 * 20261202134447): a system row (custom = false) may only change `enabled`
 * and cannot be deleted, a custom row is the user's own. The guard is the
 * authority; these writes ask only for what it allows, so the UI never
 * reaches its errors.
 */
export type CodeListTable = "unit_size" | "data_source" | "status";

/**
 * The tables whose rows point at a code-list row, as `noun` for the message
 * that says why a custom row in use cannot be deleted, counted as rows of the referencing
 * table (a unit with several periods counts once per period). Only references that
 * block the delete (ON DELETE RESTRICT / NO ACTION) are listed: the rest are
 * set to null by the database and do not stop it.
 */
const blockingReferences: Record<
  CodeListTable,
  ReadonlyArray<{ table: string; column: string; noun: [string, string] }>
> = {
  unit_size: [
    {
      table: "legal_unit",
      column: "unit_size_id",
      noun: ["legal unit", "legal units"],
    },
    {
      table: "establishment",
      column: "unit_size_id",
      noun: ["establishment", "establishments"],
    },
    {
      table: "power_group",
      column: "unit_size_id",
      noun: ["power group", "power groups"],
    },
  ],
  status: [
    {
      table: "legal_unit",
      column: "status_id",
      noun: ["legal unit", "legal units"],
    },
    {
      table: "establishment",
      column: "status_id",
      noun: ["establishment", "establishments"],
    },
  ],
  data_source: [
    {
      table: "legal_unit",
      column: "data_source_id",
      noun: ["legal unit", "legal units"],
    },
    {
      table: "establishment",
      column: "data_source_id",
      noun: ["establishment", "establishments"],
    },
    {
      table: "power_group",
      column: "data_source_id",
      noun: ["power group", "power groups"],
    },
    {
      table: "contact",
      column: "data_source_id",
      noun: ["contact", "contacts"],
    },
    {
      table: "person_for_unit",
      column: "data_source_id",
      noun: ["person link", "person links"],
    },
    {
      table: "import_definition",
      column: "data_source_id",
      noun: ["import definition", "import definitions"],
    },
  ],
};

const enabledOnly = zfd.formData({ enabled: zfd.checkbox() });

/** Saves the one thing a system row lets the user change: `enabled`. */
export async function updateSystemRowEnabled(
  table: CodeListTable,
  id: number,
  formData: FormData
): Promise<UpdateResponse> {
  const parsed = enabledOnly.safeParse(formData);
  if (!parsed.success) {
    return describeInvalidForm(parsed.error);
  }
  const client = await getServerRestClient();
  const { error } = await client
    .from(table)
    .update({ enabled: parsed.data.enabled })
    .eq("id", id);
  if (error) {
    return { status: "error", message: error.message };
  }
  return { status: "success", message: "Saved" };
}

/**
 * Deletes a custom row. A row that units still use cannot go (foreign key):
 * the message says how many use it and points to Enabled instead of showing
 * the constraint error.
 */
export async function deleteCustomRow(
  table: CodeListTable,
  id: number,
  name: string
): Promise<UpdateResponse> {
  const client = await getServerRestClient();
  const { error } = await client
    .from(table)
    .delete()
    .eq("id", id)
    .eq("custom", true);
  if (!error) {
    return { status: "success", message: `“${name}” deleted` };
  }
  // 23503 foreign_key_violation (NO ACTION), 23001 restrict_violation (RESTRICT).
  if (error.code !== "23503" && error.code !== "23001") {
    return { status: "error", message: error.message };
  }
  const uses: string[] = [];
  for (const ref of blockingReferences[table]) {
    const { count, error: countError } = await client
      .from(ref.table as "legal_unit")
      .select("id", { count: "exact", head: true })
      .eq(ref.column as "id", id);
    if (countError) {
      return { status: "error", message: countError.message };
    }
    const n = count ?? 0;
    if (n > 0) {
      uses.push(
        `${n.toLocaleString("en")} ${n === 1 ? ref.noun[0] : ref.noun[1]}`
      );
    }
  }
  const usedBy = uses.length > 0 ? uses.join(", ") : "other records";
  return {
    status: "error",
    message: `“${name}” cannot be deleted: it is used by ${usedBy}. Turn off Enabled to hide it instead.`,
  };
}
