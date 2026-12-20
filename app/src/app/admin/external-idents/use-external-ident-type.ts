import { getBrowserRestClient } from "@/context/RestClientStore";
import { Tables } from "@/lib/database.types";
import useSWR from "swr";

/** One identifier type by its code, for the type's page and its exemptions page. */
export function useExternalIdentType(code: string) {
  const { data, error, isLoading, mutate } = useSWR(
    ["/admin/external_ident_type", code],
    async () => {
      const client = await getBrowserRestClient();
      const { data, error } = await client
        .from("external_ident_type")
        .select("*")
        .eq("code", code)
        .maybeSingle();
      if (error) throw new Error(error.message, { cause: error });
      return data;
    }
  );
  return {
    externalIdentType: data ?? null,
    isLoading,
    error,
    refreshExternalIdentType: mutate,
  };
}
