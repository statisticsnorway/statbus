"use client";

import Link from "next/link";
import useSWR from "swr";
import { ExternalLink } from "lucide-react";
import { getBrowserRestClient } from "@/context/RestClientStore";
import type { MessageUnit } from "@/lib/import-issue-help";

/**
 * The unit's id, found by its identifiers as the message gives them: an error message names units
 * by their identifiers, never by id, so the link finds the unit the way a person would. One may
 * have changed since the job ran (that is the fix), so each is tried in turn.
 */
async function findUnitId(unit: MessageUnit): Promise<number | null> {
  const client = await getBrowserRestClient();
  for (const [code, value] of Object.entries(unit.identifiers)) {
    const { data } = await client
      .from("external_ident")
      .select("legal_unit_id, establishment_id, external_ident_type!inner(code)")
      .eq("external_ident_type.code", code)
      .eq("ident", value)
      .maybeSingle();
    const id = unit.unitType === "legal_unit" ? data?.legal_unit_id : data?.establishment_id;
    if (id) return id;
  }
  return null;
}

/**
 * A link to the General info page of a unit an error message names, where its identifiers are edited.
 * It opens in a new tab, so the job's page and the error being read stay open beside it.
 */
export function MessageUnitLink({ unit }: { unit: MessageUnit }) {
  const kind = unit.unitType === "legal_unit" ? "legal unit" : "establishment";
  const { data: id } = useSWR(["message-unit", unit.unitType, JSON.stringify(unit.identifiers)], () =>
    findUnitId(unit)
  );
  const label = `${kind} '${unit.name}'`;
  if (!id) return <strong>{label}</strong>;
  return (
    <Link
      href={`/${unit.unitType === "legal_unit" ? "legal-units" : "establishments"}/${id}/general-info`}
      className="inline-flex items-center gap-0.5 font-bold text-sky-700 underline"
      target="_blank"
      rel="noopener noreferrer"
      title="Opens in a new tab"
      data-message-unit-link
    >
      {label}
      <ExternalLink className="h-3 w-3" aria-hidden />
    </Link>
  );
}
