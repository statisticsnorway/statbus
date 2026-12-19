"use server";
import { getServerRestClient } from "@/context/RestClientStore";
import { zfd } from "zod-form-data";
import { z } from "zod";
import { describeInvalidForm } from "@/components/form/metadata-validation";

const base = z.object({
  name: z.string().min(1, "Name is required"),
  code: z
    .string()
    .min(1, "Code is required")
    .regex(/^[a-z0-9_]+$/, "Only lowercase letters, digits and underscores"),
  description: z.string().optional(),
  priority: z.coerce.number().int().min(1, "Priority is required"),
  enabled: zfd.checkbox(),
});

const schema = zfd.formData(
  z.discriminatedUnion("shape", [
    base.extend({
      shape: z.literal("regular"),
      labels: z.string().optional(),
    }),
    base.extend({
      shape: z.literal("hierarchical"),
      labels: z.string().min(1, "Label is required for hierarchical idents"),
    }),
  ])
);

export async function createExternalIdentType(
  _prevState: unknown,
  formData: FormData
): Promise<UpdateResponse> {
  const client = await getServerRestClient();
  const validatedFields = schema.safeParse(formData);

  if (!validatedFields.success) {
    return describeInvalidForm(validatedFields.error);
  }

  const { error } = await client
    .from("external_ident_type")
    .insert(validatedFields.data);

  if (error) {
    return { status: "error", message: error.message };
  }

  return {
    status: "success",
    message: "External ident type successfully created",
  };
}

/** The rule as edited in the dialog (value-rule-editor), sent beside the type's fields. */
const ruleSchema = zfd.formData({
  rule_changed: z.enum(["true", "false"]).optional(),
  value_expression: z.string().optional(),
  rule_message: z.string().optional(),
  check_function: z.string().optional(),
  confirmed_count: z.coerce.number().int().optional(),
  remove_exemption_ids: z.string().optional(),
});

/**
 * Save of the identifier type dialog, its one commit point: public.external_ident_type_save
 * writes the fields and, when the rule changed, sets it and exempts the stored values the admin
 * was shown (confirmed_count), and removes the exemptions marked by Remove, in one transaction.
 */
export async function updateExternalIdentType(
  id: number,
  _prevState: unknown,
  formData: FormData
): Promise<UpdateResponse> {
  const client = await getServerRestClient();
  const validatedFields = schema.safeParse(formData);

  if (!validatedFields.success) {
    return describeInvalidForm(validatedFields.error);
  }
  const rule = ruleSchema.parse(formData);
  const fields = validatedFields.data;

  const { error } = await client.rpc("external_ident_type_save", {
    type_id: id,
    name: fields.name,
    code: fields.code,
    description: fields.description ?? "",
    shape: fields.shape,
    labels: fields.shape === "hierarchical" ? (fields.labels ?? "") : "",
    priority: fields.priority,
    enabled: fields.enabled,
    rule_changed: rule.rule_changed === "true",
    value_expression: rule.value_expression ?? "",
    rule_message: rule.rule_message ?? "",
    check_function: rule.check_function ?? "",
    confirmed_count: rule.confirmed_count ?? 0,
    remove_exemption_ids: (rule.remove_exemption_ids ?? "")
      .split(",")
      .filter((id) => id !== "")
      .map(Number),
  });

  if (error) {
    return { status: "error", message: error.message };
  }
  return {
    status: "success",
    message: "External ident type successfully updated",
  };
}
