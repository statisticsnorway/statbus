"use client";
import Link from "next/link";
import { useState } from "react";
import { getBrowserRestClient } from "@/context/RestClientStore";
import { useGuardedEffect } from "@/hooks/use-guarded-effect";
import {
  Tooltip,
  TooltipContent,
  TooltipProvider,
  TooltipTrigger,
} from "@/components/ui/tooltip";

type Exemption = {
  reason: string;
  edit_at: string;
  edit_by_user_id: number;
};

/**
 * Marks an identifier value that is stored only because it is exempt from its type's rule
 * (public.external_ident_exemption): "exempt", with the reason, who and when on hover, and a link
 * to the type's exemptions page, filtered to the value, where it can be removed once the unit's
 * value is corrected.
 * Shows nothing for a value without an exemption.
 */
export function ExemptMark({
  identCode,
  value,
}: {
  readonly identCode: string;
  readonly value: string;
}) {
  const [exemption, setExemption] = useState<Exemption | null>(null);
  const [who, setWho] = useState<string | null>(null);

  useGuardedEffect(
    () => {
      let cancelled = false;
      (async () => {
        const client = await getBrowserRestClient();
        const { data } = await client
          .from("external_ident_exemption")
          .select(
            "reason, edit_at, edit_by_user_id, type:external_ident_type!inner(code)"
          )
          .eq("type.code", identCode)
          .eq("ident", value)
          .maybeSingle();
        if (cancelled) return;
        setExemption(data ?? null);
        if (!data) return;
        const { data: user } = await client
          .from("user")
          .select("display_name, email")
          .eq("id", data.edit_by_user_id)
          .maybeSingle();
        if (!cancelled) setWho(user?.display_name || user?.email || null);
      })();
      return () => {
        cancelled = true;
      };
    },
    [identCode, value],
    "ExemptMark:load"
  );

  if (!exemption) return null;
  return (
    <TooltipProvider>
      <Tooltip>
        <TooltipTrigger asChild>
          <Link
            href={`/admin/external-idents/${encodeURIComponent(identCode)}/exemptions?search=${encodeURIComponent(value)}`}
            className="self-start mt-1 rounded border border-amber-400 bg-amber-50 px-1.5 text-xs text-amber-800 hover:bg-amber-100"
            data-testid="exempt-mark"
          >
            exempt
          </Link>
        </TooltipTrigger>
        <TooltipContent data-testid="exempt-mark-details">
          <div>{exemption.reason}</div>
          <div>
            Recorded by {who ?? `user ${exemption.edit_by_user_id}`} on{" "}
            {exemption.edit_at.slice(0, 10)}
          </div>
          <div>Click to see this exemption.</div>
        </TooltipContent>
      </Tooltip>
    </TooltipProvider>
  );
}
