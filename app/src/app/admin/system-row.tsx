"use client";
import { useState, useTransition } from "react";
import { Lock, Loader2, Trash2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import { deleteCustomRow, type CodeListTable } from "./code-list-rows";

/**
 * The shared treatment of system and custom rows in the admin code-list
 * editors. A system row (custom = false) comes with StatBus: only Enabled can
 * change and it cannot be deleted, as admin.shipped_row_guard enforces. A
 * custom row is the user's own: every field edits and it can be deleted.
 */

/** The Custom column: ✓ for a custom row, a locked "System" mark otherwise. */
export function CustomOrSystemBadge({ custom }: { readonly custom: boolean }) {
  return custom ? (
    <span className="inline-flex items-center px-2.5 py-0.5 rounded-full text-xs font-medium bg-green-100 text-green-800">
      Custom
    </span>
  ) : (
    <span
      className="inline-flex items-center gap-1 px-2.5 py-0.5 rounded-full text-xs font-medium bg-slate-100 text-slate-700"
      title="System row: only Enabled can be changed"
    >
      <Lock className="w-3 h-3" aria-hidden />
      System
    </span>
  );
}

/** The line at the top of a system row's dialog. */
export function SystemRowNotice() {
  return (
    <p
      role="note"
      className="flex items-center gap-2 rounded-md border border-slate-200 bg-slate-50 px-3 py-2 text-sm text-slate-700"
    >
      <Lock className="w-4 h-4 shrink-0" aria-hidden />
      System row: only Enabled can be changed
    </p>
  );
}

/**
 * Delete for a custom row, in its dialog. The first click asks to confirm;
 * the second deletes. A row still in use is refused with the counts of what
 * uses it.
 */
export function DeleteCustomRowButton({
  table,
  id,
  name,
  onDeleted,
}: {
  readonly table: CodeListTable;
  readonly id: number;
  readonly name: string;
  readonly onDeleted: () => void;
}) {
  const [confirming, setConfirming] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [pending, startTransition] = useTransition();

  const handleClick = () => {
    if (!confirming) {
      setConfirming(true);
      return;
    }
    startTransition(async () => {
      const result = await deleteCustomRow(table, id, name);
      if (result?.status === "success") {
        onDeleted();
      } else {
        setConfirming(false);
        setMessage(result?.message ?? "Delete failed");
      }
    });
  };

  return (
    <div className="flex flex-col items-start gap-1 pb-2">
      <Button
        type="button"
        variant={confirming ? "destructive" : "outline"}
        disabled={pending}
        onClick={handleClick}
        className={confirming ? "" : "text-red-600"}
      >
        {pending ? (
          <Loader2 className="animate-spin" aria-hidden />
        ) : (
          <Trash2 className="w-4 h-4" aria-hidden />
        )}
        {pending ? "Deleting…" : confirming ? "Confirm delete" : "Delete"}
      </Button>
      {message && (
        <p role="alert" className="text-sm text-red-600">
          {message}
        </p>
      )}
    </div>
  );
}
