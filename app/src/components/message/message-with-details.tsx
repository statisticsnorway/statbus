"use client";
import { Info } from "lucide-react";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";

/**
 * A short message for people, with the full explanation behind an (i). The database gives both
 * for a refused identifier value: the message (admin.external_ident_rule_sql) and the rule's
 * explanation (admin.external_ident_rule_explanation). Without details only the message shows.
 */
export function MessageWithDetails({
  message,
  details,
}: {
  readonly message: string;
  readonly details?: string | null;
}) {
  return (
    <span className="inline-flex items-start gap-1">
      <span>{message}</span>
      {details ? (
        <Popover>
          <PopoverTrigger
            type="button"
            aria-label="Explanation"
            data-testid="message-details-trigger"
            className="mt-0.5 shrink-0 text-current opacity-70 hover:opacity-100"
          >
            <Info className="h-3.5 w-3.5" />
          </PopoverTrigger>
          <PopoverContent
            className="w-96 text-xs whitespace-pre-wrap"
            data-testid="message-details"
          >
            {details}
          </PopoverContent>
        </Popover>
      ) : null}
    </span>
  );
}
