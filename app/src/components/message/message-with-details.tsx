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
  side,
}: {
  readonly message: string;
  readonly details?: string | null;
  /** Where the explanation opens; a toast at the screen's edge opens it to the left. */
  readonly side?: "top" | "right" | "bottom" | "left";
}) {
  return (
    <span>
      <span>{message}</span>
      {details ? (
        <Popover>
          <PopoverTrigger
            type="button"
            aria-label="Explanation"
            data-testid="message-details-trigger"
            className="ml-1 inline-block align-[-2px] text-current opacity-70 hover:opacity-100"
          >
            <Info className="h-3.5 w-3.5" />
          </PopoverTrigger>
          <PopoverContent
            side={side}
            className="z-[200] w-96 text-xs whitespace-pre-wrap"
            data-testid="message-details"
          >
            {details}
          </PopoverContent>
        </Popover>
      ) : null}
    </span>
  );
}
