"use server";
import { createServerLogger } from "@/lib/server-logger";
import { getServerRestClient } from "@/context/RestClientStore";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { describeInvalidForm } from "@/components/form/metadata-validation";
import { zfd } from "zod-form-data";
import { _parseAuthStatusRpcResponseToAuthStatus } from "@/lib/auth.types";

const externalIdentsSchema = zfd.formData(
  z.record(
    z.string(),
    z
      .string()
      .regex(/^[^\s]*$/, {
        message: "Value must not contain spaces",
      })
      .optional()
  )
);

/**
 * Constructs a hierarchical identifier path from form data.
 * Form fields are named like: census_ident_census, census_ident_region, census_ident_surveyor, census_ident_unit_no
 * The labels (like "census.region.surveyor.unit_no") tell us the level names.
 */
function constructHierarchicalPath(
  identTypeCode: string,
  labels: string,
  formData: Record<string, string | undefined>
): string | null {
  const levelNames = labels.split(".");
  const parts: string[] = [];

  for (const levelName of levelNames) {
    const fieldKey = `${identTypeCode}_${levelName}`;
    const value = formData[fieldKey];
    if (value) {
      parts.push(value);
    } else {
      // If any level is empty, stop constructing the path
      break;
    }
  }

  // Return null if no parts, otherwise join with dots
  return parts.length > 0 ? parts.join(".") : null;
}

export async function updateExternalIdent(
  id: string,
  unitType: "establishment" | "legal_unit",
  _prevState: unknown,
  formData: FormData
): Promise<UpdateResponse> {
  const logger = await createServerLogger();
  const client = await getServerRestClient();
  // The note on the change (optional, free text), written to the unit's notes with it: not an identifier.
  const editNote = String(formData.get("edit_note") ?? "");
  formData.delete("edit_note");
  const validatedFields = externalIdentsSchema.safeParse(formData);
  // Read the types on every edit rather than from the server's cached base data: an admin's
  // saved type takes effect on the next edit.
  const { data: externalIdentTypes, error: typesError } = await client
    .from("external_ident_type_enabled")
    .select("id, code, shape, labels");
  if (typesError || !externalIdentTypes) {
    return {
      status: "error",
      message: typesError?.message ?? "Could not read the identifier types",
    };
  }

  if (!validatedFields.success) {
    return describeInvalidForm(validatedFields.error);
  }
  const { data } = await client.rpc("auth_status", undefined, { get: true });
  const parsedAuthStatus = _parseAuthStatusRpcResponseToAuthStatus(data);

  if (!parsedAuthStatus.isAuthenticated || !parsedAuthStatus.user) {
    logger.warn("User is not authenticated or user details are missing.");
    return {
      status: "error",
      message: "User not authenticated.",
    };
  }
  // Get first key to determine which identifier type we're editing
  const firstKey = Object.keys(validatedFields.data)[0];

  // Detect if this is a hierarchical identifier by checking for underscore pattern
  // e.g., "census_ident_census" -> "census_ident"
  const identTypeCode =
    firstKey.includes("_") &&
    externalIdentTypes.some(
      (t) => t.shape === "hierarchical" && firstKey.startsWith(t.code + "_")
    )
      ? firstKey.substring(0, firstKey.lastIndexOf("_"))
      : firstKey;

  // For hierarchical types, find the actual type code by checking prefixes
  const identType = externalIdentTypes.find((type) => {
    if (type.shape === "hierarchical" && type.labels) {
      // Check if any form key starts with this type's code followed by underscore
      return Object.keys(validatedFields.data).some((key) =>
        key.startsWith(type.code + "_")
      );
    }
    return type.code === firstKey;
  });

  if (!identType) {
    return {
      status: "error",
      message: `Invalid external identifier type: ${firstKey}`,
    };
  }
  const identTypeId = identType.id;
  const isHierarchical = identType.shape === "hierarchical";

  // Construct the value based on identifier type
  let newIdentValue: string | null = null;
  if (isHierarchical && identType.labels) {
    newIdentValue = constructHierarchicalPath(
      identType.code!,
      identType.labels as string,
      validatedFields.data
    );
  } else {
    newIdentValue = validatedFields.data[firstKey] || null;
  }

  try {
    // One change of one identifier, noted on the unit (public.external_ident_correct): with the note
    // when given, else with who made it. The database refuses removing the unit's last identifier
    // and a value another unit holds, with a message that says so.
    const response = await client.rpc("external_ident_correct", {
      p_unit_type: unitType,
      p_unit_id: parseInt(id),
      p_code: identType.code!,
      p_new_value: newIdentValue ?? "",
      p_note: editNote ?? "",
    });
    if (response.error) {
      logger.error(response.error, `failed to update ${identType.code}`);
      // The database's message names the identifier (admin.external_ident_rule_sql); its hint
      // is the rule's full explanation (admin.external_ident_rule_explanation).
      return {
        status: "error",
        message: response.error.message,
        details: response.error.hint || null,
      };
    }

    revalidatePath(`/${unitType}s/${id}`);
    return {
      status: "success",
      message: `${identType.code} successfully updated`,
    };
  } catch (error) {
    return {
      status: "error",
      message: `failed to update ${identType.code}`,
    };
  }
}
