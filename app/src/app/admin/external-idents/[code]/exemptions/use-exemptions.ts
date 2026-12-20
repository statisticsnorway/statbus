import useSWR from "swr";
import { getBrowserRestClient } from "@/context/RestClientStore";
import { Tables } from "@/lib/database.types";

export type Exemption = Pick<
  Tables<"external_ident_exemption">,
  "id" | "ident" | "reason" | "edit_at" | "edit_by_user_id"
>;

/** How many exemptions a type has, counted by the database (no rows fetched). */
export function useExemptionCount(typeId: number | null) {
  const { data } = useSWR(
    typeId === null ? null : ["/admin/external_ident_exemption/count", typeId],
    async () => {
      const client = await getBrowserRestClient();
      const { count, error } = await client
        .from("external_ident_exemption")
        .select("id", { count: "exact", head: true })
        .eq("type_id", typeId!);
      if (error) throw new Error(error.message, { cause: error });
      return count ?? 0;
    }
  );
  return data ?? null;
}

/**
 * One page of a type's exemptions, ordered by value and filtered by a part of it, with the
 * count of all that match: the database pages (PostgREST range) and counts, so a type with
 * tens of thousands of exemptions sends only the rows shown.
 */
export function useExemptionPage(
  typeId: number | null,
  search: string,
  page: number,
  pageSize: number
) {
  const { data, error, isLoading, mutate } = useSWR(
    typeId === null
      ? null
      : ["/admin/external_ident_exemption", typeId, search, page, pageSize],
    async () => {
      const client = await getBrowserRestClient();
      let query = client
        .from("external_ident_exemption")
        .select("id, ident, reason, edit_at, edit_by_user_id", {
          count: "exact",
        })
        .eq("type_id", typeId!);
      if (search !== "") query = query.ilike("ident", `%${search}%`);
      const from = page * pageSize;
      const { data, count, error } = await query
        .order("ident")
        .range(from, from + pageSize - 1);
      if (error) throw new Error(error.message, { cause: error });
      const rows = (data ?? []) as Exemption[];
      const userIds = [...new Set(rows.map((row) => row.edit_by_user_id))];
      const { data: users } =
        userIds.length === 0
          ? { data: [] }
          : await client
              .from("user")
              .select("id, display_name, email")
              .in("id", userIds);
      const userNames = Object.fromEntries(
        (users ?? []).map((user) => [
          user.id,
          user.display_name || user.email || `user ${user.id}`,
        ])
      ) as Record<number, string>;
      return { rows, count: count ?? 0, userNames };
    },
    { keepPreviousData: true }
  );
  return { data, error, isLoading, refresh: mutate };
}
