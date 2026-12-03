"use server";
import { getServerRestClient } from "@/context/RestClientStore";
import { zfd } from "zod-form-data";
import { describeInvalidForm } from "@/components/form/metadata-validation";
import { describeRowInUse } from "./code-list-usage";

/**
 * Writes shared by the admin code-list editors (unit sizes, data sources,
 * statuses). Their tables carry admin.shipped_row_guard (migration
 * 20261202134447): a system row (custom = false) may only change `enabled`
 * and cannot be deleted, a custom row is the user's own. The guard is the
 * authority; these writes ask only for what it allows, so the UI never
 * reaches its errors.
 */
export type CodeListTable = "unit_size" | "data_source" | "status";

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
 * the message says how many units use it (public.code_list_row_usage) and points to Enabled instead of showing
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
  const { data: usage, error: usageError } = await client.rpc(
    "code_list_row_usage",
    { p_table: table, p_id: id }
  );
  if (usageError) {
    return { status: "error", message: usageError.message };
  }
  return { status: "error", message: describeRowInUse(
      name,
      (usage ?? []).map((u) => ({
        table_name: String(u.table_name),
        uses: Number(u.uses),
      }))
    ) };
}
