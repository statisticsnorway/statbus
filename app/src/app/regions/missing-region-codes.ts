"use client";
import useSWR from "swr";
import { useAtomValue } from "jotai";
import { restClientAtom } from "@/atoms/rest-client";

/** A region code of kind missing (public.region_kind): the list's code for no region. */
export interface MissingRegionCode {
  code: string;
  name: string;
}

/**
 * The note shown beside "No region": which codes of the region list mean no region, so a person
 * who sent 99 sees why the unit has none (5necw2). Codes sharing a name are named once:
 * "Codes 99 and 9999 (Uoppgitt) are stored as no region." Null when the list has no such code.
 */
export function missingRegionNote(
  codes: readonly MissingRegionCode[]
): string | null {
  if (codes.length === 0) return null;
  const list = (items: string[]) =>
    items.length === 1
      ? items[0]
      : `${items.slice(0, -1).join(", ")} and ${items[items.length - 1]}`;
  const names = [...new Set(codes.map((c) => c.name))];
  const named =
    names.length === 1
      ? `${list(codes.map((c) => c.code))} (${names[0]})`
      : list(codes.map((c) => `${c.code} (${c.name})`));
  return `${codes.length === 1 ? "Code" : "Codes"} ${named} ${codes.length === 1 ? "is" : "are"} stored as no region.`;
}

/** The codes of kind missing in the region list, in path order. */
export function useMissingRegionCodes(): MissingRegionCode[] {
  const client = useAtomValue(restClientAtom);
  const { data } = useSWR(
    client ? ["regions:missing-codes"] : null,
    async () => {
      const { data: rows, error } = await client!
        .from("region")
        .select("code, name")
        .eq("kind", "missing")
        .order("path");
      if (error) throw error;
      return (rows ?? []).map((r) => ({
        code: r.code ?? "",
        name: r.name ?? "",
      }));
    }
  );
  return data ?? [];
}
